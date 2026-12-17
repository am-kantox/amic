defmodule AmicNlp.Content do
  @moduledoc """
  Content analysis over an actor's latest public posts (up to 100 toots).

  Goes beyond fixed interest-lexicon matching by combining three signals from
  each post's text:

    1. **Curated topics** from `AmicNlp.Topic.extract/1` (high-level themes such
       as `elixir`, `rust`, `photography`).
    2. **Hashtags** (`#tag`) extracted directly from post text/HTML.
    3. **Salient content terms** — recurring non-stopword vocabulary across the
       actor's latest toots (multilingual, supporting Latin and Cyrillic scripts).

  When aggregated across up to 100 latest posts, curated topics and hashtags are
  kept immediately while free-text terms must recur across multiple posts (when
  the actor has enough posts) so one-off words do not add noise. The resulting
  recency-weighted, log-damped, L2-normalised sparse vector plugs directly into
  `actor_topics` and drives both `:semantic` graph edges and `AmicCore.Score`
  ranking.
  """

  alias AmicNlp.{Language, Topic}

  @default_max_posts 100
  @default_max_terms 30
  @default_max_terms_per_post 20
  @min_term_length 4
  @half_life_days 30.0

  @extra_stopwords MapSet.new(~w(
    about after again also another back because been before being between both
    came come could didn does doing done down each even every from good great
    have having here into just know like little look made make many more most
    much must need never next nice only other our over own part people really
    right said same should some something still such take than that their them
    then there these they thing think this those through time today too under
    very want well were what when where which while will with would year years
    your youve youre dont cant wont isnt arent wasnt werent doesnt didnt havent
    http https www com org net mastodon status statuses reblog boost reply quote
    todo para como pero porque cuando donde quien cual unos unas sobre entre
    desde hasta hacia tambien también muy mas más esta está este esto estos
    estas eran fueron sido tiene tienen hacer hace puede pueden
    avec pour dans plus tout tous cette sont être fait faire comme mais nous vous
    auch noch oder aber sehr mehr kann sind wird werden haben dieser diese
    anche come sono essere stato fare molto tutto tutti questa questo
    этот этой этим этом этого этой этих была были быть есть надо очень можно
    просто только чтобы когда через после перед здесь сейчас потом почти
  ))

  @doc """
  Extract derived content features (curated topics, hashtags, and salient terms)
  from a single post's HTML or plain text.

  Returns a deduplicated list of feature strings suitable for storing in
  `posts.topics`.
  """
  @spec extract_terms(String.t() | nil, keyword()) :: [String.t()]
  def extract_terms(text, opts \\ [])

  def extract_terms(text, opts) when is_binary(text) do
    max_per_post = Keyword.get(opts, :max_terms, @default_max_terms_per_post)

    topics = text |> Topic.extract() |> Map.keys()
    hashtags = extract_hashtags(text)
    keywords = extract_keywords(text, max_per_post)

    (topics ++ hashtags ++ keywords)
    |> Enum.uniq()
    |> Enum.take(max_per_post + length(topics) + length(hashtags))
  end

  def extract_terms(_, _opts), do: []

  @doc """
  Extract lowercase `#hashtag` tokens from HTML or plain text.
  """
  @spec extract_hashtags(String.t()) :: [String.t()]
  def extract_hashtags(text) when is_binary(text) do
    plain =
      text
      |> String.replace(~r/<[^>]+>/, " ")
      |> String.replace(~r/&[a-z#0-9]+;/i, " ")

    Regex.scan(~r/(?:^|[\s(])#([\p{L}\p{N}_]{2,40})/u, plain)
    |> Enum.map(fn [_, tag] -> "#" <> String.downcase(tag) end)
    |> Enum.uniq()
  end

  @doc """
  Build a normalised content profile vector from up to `:max_posts` (default 100)
  posts. Each post map must carry `:topics` (list of feature strings) and
  optionally `:published_at`.

  Returns `%{term => weight}` with L2 norm `1.0`, capped at `:max_terms`
  (default 30) highest-weight terms.
  """
  @spec build_profile([map()], keyword()) :: %{String.t() => float()}
  def build_profile(posts, opts \\ []) when is_list(posts) do
    max_posts = Keyword.get(opts, :max_posts, @default_max_posts)
    max_terms = Keyword.get(opts, :max_terms, @default_max_terms)
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    half_life = Keyword.get(opts, :half_life_days, @half_life_days)

    recent =
      posts
      |> Enum.sort_by(&post_sort_key/1, :desc)
      |> Enum.take(max_posts)

    post_count = length(recent)
    min_doc_freq = if post_count >= 5, do: 2, else: 1
    curated = MapSet.new(Topic.topics())

    # Track both recency-weighted score and document frequency per term.
    {weights, doc_freqs} =
      Enum.reduce(recent, {%{}, %{}}, fn post, {w_acc, df_acc} ->
        decay = recency_weight(Map.get(post, :published_at), now, half_life)
        terms = post |> Map.get(:topics, []) |> List.wrap() |> Enum.uniq()

        Enum.reduce(terms, {w_acc, df_acc}, fn term, {wa, da} ->
          boost =
            cond do
              MapSet.member?(curated, term) -> 1.5
              String.starts_with?(term, "#") -> 1.35
              true -> 1.0
            end

          {
            Map.update(wa, term, decay * boost, &(&1 + decay * boost)),
            Map.update(da, term, 1, &(&1 + 1))
          }
        end)
      end)

    filtered =
      weights
      |> Enum.filter(fn {term, _w} ->
        MapSet.member?(curated, term) or
          String.starts_with?(term, "#") or
          Map.get(doc_freqs, term, 0) >= min_doc_freq
      end)
      |> Enum.map(fn {term, w} -> {term, :math.log(1.0 + w)} end)
      |> Enum.sort_by(fn {term, w} -> {-w, term} end)
      |> Enum.take(max_terms)
      |> Map.new()

    normalise(filtered)
  end

  defp extract_keywords(text, limit) do
    stopwords = all_stopwords()

    text
    |> Language.tokenize()
    |> Enum.reject(fn token ->
      String.length(token) < @min_term_length or
        numeric?(token) or
        MapSet.member?(stopwords, token)
    end)
    |> Enum.frequencies()
    |> Enum.sort_by(fn {term, count} -> {-count, term} end)
    |> Enum.take(limit)
    |> Enum.map(&elem(&1, 0))
  end

  defp all_stopwords do
    lang_words =
      Language.languages()
      |> Enum.flat_map(&Language.stopwords/1)
      |> MapSet.new()

    MapSet.union(lang_words, @extra_stopwords)
  end

  defp numeric?(token), do: Regex.match?(~r/^\d+$/u, token)

  defp post_sort_key(%{published_at: %DateTime{} = dt}), do: DateTime.to_unix(dt)
  defp post_sort_key(_), do: 0

  defp recency_weight(nil, _now, _half_life), do: 1.0

  defp recency_weight(%DateTime{} = published, now, half_life) do
    age_days = max(DateTime.diff(now, published, :second), 0) / 86_400.0
    :math.pow(0.5, age_days / half_life)
  end

  defp normalise(vec) when map_size(vec) == 0, do: %{}

  defp normalise(vec) do
    norm = :math.sqrt(Enum.reduce(vec, 0.0, fn {_k, w}, acc -> acc + w * w end))

    if norm <= 0.0 do
      %{}
    else
      Map.new(vec, fn {k, w} -> {k, w / norm} end)
    end
  end
end
