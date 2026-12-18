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

  @extra_stopwords MapSet.new(~W(
    about after again also always another around away back because been before being
    better between both came come could didn does doing done down each else enough
    even ever every everyone everything feel find first from getting give goes going
    good great guess hard have having hear here high however idea into isnt just keep
    kind know last least left less lets life like likely line little long look looking
    looks lot lots made make makes making many maybe mean means might mind minute
    minutes miss more most much must name need needed needs never next nice night
    nothing notice number often once only open order other others otherwise ought our
    ourselves over own part people person place play point post posts pretty probably
    problem put quite rather read reading real really reason remember right said same
    saying says second seem seems seen send sense several shall should show side
    since small some someone something sometimes soon sorry sort sound start started
    still stop stuff such sure take taken takes taking talk talking tell than thank
    thanks that thats their them then there theres these they theyre thing things
    think thinking this those though thought three through time times today together
    told tomorrow tonight took toward towards tried true truly trying turn turned
    under understand until upon used using usually very wait waiting want wanted wants
    wasnt watch water week weeks well went were werent what whats when where whether
    which while whole whom whose will with without wont word words work working works
    world worse worst would wouldnt write writing wrong wrote yeah year years yesterday
    your youre yourself youve dont cant havent doesnt didnt arent wasnt
    http https www com org net io co mastodon status statuses reblog boost reply quote
    todo para como pero porque cuando donde quien cual unos unas sobre entre desde
    hasta hacia tambien también muy mas más esta está este esto estos estas eran
    fueron sido tiene tienen hacer hace puede pueden ahora siempre nunca mucho poco
    algo nada alguien nadie bueno malo mejor peor creo pienso quiero digo dice
    avec pour dans plus tout tous cette sont être fait faire comme mais nous vous
    bien aussi encore toujours jamais beaucoup peu rien quelque autre autres
    auch noch oder aber sehr mehr kann sind wird werden haben dieser diese dieses
    nicht immer wieder schon ganz viel wenig etwas nichts gut schlecht
    anche come sono essere stato fare molto tutto tutti questa questo sempre mai
    этот этой этим этом этого этой этих была были быть есть надо очень можно
    просто только чтобы чтоб когда через после перед здесь сейчас потом почти
    идёт идет идут пошёл пошел пришёл пришел вышел нашёл нашел взял взять дать
    итоге итоге сделать сделал сделала сделали делать делает делаю делал
    случайно вообще кстати потому поэтому конечно наверное кажется думаю знаю
    хочу могу нужно нельзя будет будут будем было стать стал стала стали
    сказать сказал сказала говорит говорить говорил видел видеть смотреть смотрю
    понять понятно значит даже если тогда теперь туда сюда куда откуда почему
    зачем какой какая какие какое какого какой каких который которая которые
    которое которого которой которых свой своя свои своё свое своих своим себе
    собой меня мной тебя тебе тобой него нему неё нее ними весь вся всё все
    всех всем всего всегда никогда ничего никто либо нибудь разве вроде типа
    прям прямо короче ладно хорошо плохо больше меньше лучше хуже много мало
    один одна одно одни одного одной другой другая другие других самый самая
    самые самом самое такой такая такие такое таких каждый любая любой сколько
    столько совсем слишком достаточно вполне именно ведь лишь хотя хоть пока
    вдруг снова опять вместе рядом вокруг внутри между около против среди
    вместо кроме ради время жизнь день дня дней года году лет люди людей человек
    дело дела руки место слово слова вопрос ответ раза нужен нужна нужны должен
    должна должны хочет хотят может могут имеет стоит жить живёт живет работать
    работает читать читаю писать пишет пишу написал пост посты коммент спасибо
    привет пожалуйста извините утро вечер ночь сегодня вчера завтра неделю месяц
    собственно действительно реально серьёзно серьезно обычно иногда часто редко
    быстро долго скоро давно рано поздно сразу постепенно особенно примерно точно
    наверняка видимо очевидно впрочем однако зато причём причем итак например
    допустим скажем интересно странно смешно грустно классно круто супер отлично
    нормально ужасно страшно сложно легко простой новый новая новые нового старый
    большой маленький первый второй последний целый разные разных
  ))

  @doc """
  Strip HTML, ActivityPub mention spans/links, bare `@mentions`, and URLs from
  post text so usernames and domains never leak into keyword extraction or LLM
  digests.
  """
  @spec clean_text(String.t() | nil) :: String.t()
  def clean_text(nil), do: ""

  def clean_text(text) when is_binary(text) do
    text
    # Remove Mastodon h-card / mention anchors wholesale so @username never leaks,
    # while preserving hashtag anchors (`class="mention hashtag"`).
    |> String.replace(~r/<span[^>]*class="[^"]*h-card[^"]*"[^>]*>.*?<\/span>/isu, " ")
    |> String.replace(
      ~r/<a(?![^>]*\bhashtag\b)[^>]*class="[^"]*\bmention\b[^"]*"[^>]*>.*?<\/a>/isu,
      " "
    )
    |> String.replace(~r/<\/?span[^>]*>/iu, "")
    |> String.replace(~r/<[^>]+>/u, " ")
    |> decode_entities()
    # Remove bare URLs and @mentions (including @user@domain).
    |> String.replace(~r/https?:\/\/\S+/iu, " ")
    |> String.replace(~r/\bwww\.\S+/iu, " ")
    |> String.replace(~r/(?:^|[\s(\[.,;:!?])@[\p{L}\p{N}._-]+(?:@[\p{L}\p{N}._-]+)?/u, " ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  def clean_text(_), do: ""

  @doc """
  Build a compact, mention-free, URL-free text excerpt from a list of posts
  (maps with `:text` or plain binaries) for LLM summarisation.
  """
  @spec clean_excerpt([map() | String.t()], keyword()) :: String.t()
  def clean_excerpt(posts, opts \\ []) when is_list(posts) do
    max_posts = Keyword.get(opts, :max_posts, 40)
    max_chars = Keyword.get(opts, :max_chars, 3_500)

    posts
    |> Enum.map(&post_text/1)
    |> Enum.reject(&(String.length(&1) < 12))
    |> Enum.take(max_posts)
    |> reduce_excerpt(max_chars)
  end

  @doc """
  Split `posts` into per-language excerpts, so a multilingual account gets one
  summary per language instead of one blended summary.

  Each post's language comes from its `:langs` field (a list of language codes,
  as persisted on `posts`), falling back to `AmicNlp.Language.detect/1` on the
  cleaned text. Posts whose language cannot be determined are grouped under
  `"und"`.

  Groups with fewer than `:min_posts` posts (default 3) are dropped, because a
  handful of stray posts in another language is not a language the account
  actually writes in.

  Returns `%{lang => excerpt}`. Map ordering is not significant: callers that
  need the dominant language derive it from the excerpt sizes (see
  `AmicCrawl.ContentSummary.summarise_per_language/4`).

  ## Options

    * `:max_posts` — cap on posts inspected per group (default `40`)
    * `:max_chars` — cap on excerpt characters per group (default `3_500`)
    * `:min_posts` — minimum posts for a group to be kept (default `3`)
  """
  @spec clean_excerpt_by_lang([map() | String.t()], keyword()) :: %{String.t() => String.t()}
  def clean_excerpt_by_lang(posts, opts \\ []) when is_list(posts) do
    max_chars = Keyword.get(opts, :max_chars, 3_500)

    posts
    |> posts_by_lang(opts)
    |> Map.new(fn {lang, group} ->
      texts = Enum.map(group, &post_text/1)
      {lang, reduce_excerpt(texts, max_chars)}
    end)
  end

  @doc """
  Group `posts` by language, keeping only groups with at least `:min_posts`
  (default `3`) posts whose cleaned text is at least 12 characters.
  """
  @spec posts_by_lang([map() | String.t()], keyword()) :: %{String.t() => [map() | String.t()]}
  def posts_by_lang(posts, opts \\ []) when is_list(posts) do
    min_posts = Keyword.get(opts, :min_posts, 3)

    posts
    |> Enum.map(fn post -> {post_lang(post), post, post_text(post)} end)
    |> Enum.reject(fn {_lang, _post, text} -> String.length(text) < 12 end)
    |> Enum.group_by(fn {lang, _post, _text} -> lang end, fn {_lang, post, _text} -> post end)
    |> Enum.filter(fn {_lang, group} -> length(group) >= min_posts end)
    |> Map.new()
  end

  defp post_text(%{text: t}) when is_binary(t), do: clean_text(t)
  defp post_text(t) when is_binary(t), do: clean_text(t)
  defp post_text(_), do: ""

  # Prefer the language already persisted on the post (computed at crawl time
  # from the full text); only detect when it is missing.
  defp post_lang(%{langs: [<<_::utf8, _::binary>> = lang | _]}), do: lang

  defp post_lang(post) do
    case Language.detect(post_text(post)) do
      {:ok, lang, _confidence} -> lang
      _ -> "und"
    end
  end

  defp reduce_excerpt(texts, max_chars) do
    texts
    |> Enum.reduce_while([], fn line, acc ->
      clipped = String.slice(line, 0, 240)
      next = [clipped | acc]
      joined_len = Enum.reduce(next, 0, fn s, sum -> sum + String.length(s) + 3 end)
      if joined_len > max_chars, do: {:halt, acc}, else: {:cont, next}
    end)
    |> Enum.reverse()
    |> Enum.map_join("\n", &("- " <> &1))
  end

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
    cleaned = clean_text(text)

    topics = cleaned |> Topic.extract() |> Map.keys()

    extra_hashtags =
      opts
      |> Keyword.get(:hashtags, [])
      |> Enum.flat_map(&normalise_hashtag/1)
      |> Enum.map(&String.downcase/1)

    hashtags = Enum.uniq(extract_hashtags(text) ++ extra_hashtags)
    keywords = extract_keywords(cleaned, max_per_post)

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
    text
    |> extract_raw_hashtags()
    |> Enum.map(&String.downcase/1)
    |> Enum.uniq()
  end

  @doc """
  Return up to `limit` (default `5`) most frequent hashtags across `posts`,
  preserving each hashtag's original casing as written (e.g. `#Elixir`).

  Each post may be a map with `:text` (HTML or plain text) and/or `:hashtags`
  (list of strings, e.g. from ActivityPub `tag` or Mastodon API `tags`), or a
  plain binary string.

  Hashtags are deduplicated case-insensitively within each post so a tag
  present in both ActivityPub metadata and post HTML is counted once per post.
  Across posts, frequencies are aggregated case-insensitively and the most
  frequent original spelling is kept.
  """
  @spec top_hashtags([map() | String.t()], pos_integer()) :: [String.t()]
  def top_hashtags(posts, limit \\ 5) when is_list(posts) and is_integer(limit) and limit > 0 do
    posts
    |> Enum.reduce(%{}, fn post, acc ->
      post
      |> post_raw_hashtags()
      |> Enum.uniq_by(&String.downcase/1)
      |> Enum.reduce(acc, fn tag, inner ->
        key = String.downcase(tag)

        Map.update(inner, key, {1, %{tag => 1}}, fn {count, variants} ->
          {count + 1, Map.update(variants, tag, 1, &(&1 + 1))}
        end)
      end)
    end)
    |> Enum.sort_by(fn {key, {count, _variants}} -> {-count, key} end)
    |> Enum.take(limit)
    |> Enum.map(fn {_key, {_count, variants}} ->
      variants
      |> Enum.max_by(fn {tag, count} -> {count, tag} end)
      |> elem(0)
    end)
  end

  defp post_raw_hashtags(%{text: text} = post) do
    from_text = if is_binary(text), do: extract_raw_hashtags(text), else: []

    from_meta =
      post
      |> Map.get(:hashtags, [])
      |> List.wrap()
      |> Enum.flat_map(&normalise_hashtag/1)

    from_text ++ from_meta
  end

  defp post_raw_hashtags(%{hashtags: hashtags}) do
    hashtags
    |> List.wrap()
    |> Enum.flat_map(&normalise_hashtag/1)
  end

  defp post_raw_hashtags(text) when is_binary(text), do: extract_raw_hashtags(text)
  defp post_raw_hashtags(_), do: []

  defp extract_raw_hashtags(text) when is_binary(text) do
    plain =
      text
      # Mastodon wraps hashtag text as `<a class="mention hashtag">#<span>Tag</span></a>`.
      # Strip inline `<span>` tags without inserting whitespace so `#<span>Tag</span>`
      # stays `#Tag` instead of becoming `# Tag`.
      |> String.replace(~r/<\/?span[^>]*>/iu, "")
      |> String.replace(~r/<[^>]+>/u, " ")
      |> decode_entities()

    Regex.scan(~r/(?:^|[\s(\[.,;:!?])#([\p{L}\p{N}_]{2,40})/u, plain)
    |> Enum.map(fn [_, tag] -> "#" <> tag end)
    |> Enum.reject(&numeric?(String.trim_leading(&1, "#")))
  end

  defp normalise_hashtag(tag) when is_binary(tag) do
    bare = tag |> String.trim() |> String.trim_leading("#")

    if String.length(bare) >= 2 and String.length(bare) <= 40 and
         not numeric?(bare) and Regex.match?(~r/^[\p{L}\p{N}_]+$/u, bare) do
      ["#" <> bare]
    else
      []
    end
  end

  defp normalise_hashtag(_), do: []

  @doc """
  Build a normalised content profile vector from up to `:max_posts` (default 100)
  posts. Each post map must carry `:topics` (list of feature strings) and
  optionally `:published_at`.

  ## Options

    * `:max_posts` — cap on recent posts inspected (default `100`)
    * `:max_terms` — cap on returned terms (default `30`)
    * `:now` — reference timestamp for recency decay
    * `:half_life_days` — recency half-life (default `30.0`)
    * `:extra_topics` — curated/LLM topics to fold in with high weight
    * `:corpus_df` — optional `%{term => actor_count}` map for IDF downweighting
    * `:corpus_size` — total profiled actors when `:corpus_df` is supplied

  Returns `%{term => weight}` with L2 norm `1.0`, capped at `:max_terms`
  (default 30) highest-weight terms.
  """
  @spec build_profile([map()], keyword()) :: %{String.t() => float()}
  def build_profile(posts, opts \\ []) when is_list(posts) do
    max_posts = Keyword.get(opts, :max_posts, @default_max_posts)
    max_terms = Keyword.get(opts, :max_terms, @default_max_terms)
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    half_life = Keyword.get(opts, :half_life_days, @half_life_days)
    extra_topics = Keyword.get(opts, :extra_topics, [])
    corpus_df = Keyword.get(opts, :corpus_df, %{})
    corpus_size = Keyword.get(opts, :corpus_size, 0)

    recent =
      posts
      |> Enum.sort_by(&post_sort_key/1, :desc)
      |> Enum.take(max_posts)

    post_count = length(recent)
    min_doc_freq = if post_count >= 5, do: 2, else: 1
    curated = MapSet.new(Topic.topics())
    stopwords = all_stopwords()

    # Track both recency-weighted score and document frequency per term.
    {weights, doc_freqs} =
      Enum.reduce(recent, {%{}, %{}}, fn post, {w_acc, df_acc} ->
        decay = recency_weight(Map.get(post, :published_at), now, half_life)

        terms =
          post
          |> Map.get(:topics, [])
          |> List.wrap()
          |> Enum.filter(&valid_term?(&1, curated, stopwords))
          |> Enum.uniq()

        Enum.reduce(terms, {w_acc, df_acc}, fn term, {wa, da} ->
          boost =
            cond do
              MapSet.member?(curated, term) -> 2.2
              String.starts_with?(term, "#") -> 1.6
              true -> 0.8
            end

          {
            Map.update(wa, term, decay * boost, &(&1 + decay * boost)),
            Map.update(da, term, 1, &(&1 + 1))
          }
        end)
      end)

    # Fold in LLM-derived or explicitly supplied high-level topics.
    {weights, doc_freqs, extra_set} =
      Enum.reduce(extra_topics, {weights, doc_freqs, MapSet.new()}, fn raw, {wa, da, es} ->
        term = raw |> to_string() |> String.trim() |> String.downcase()

        if term != "" and String.length(term) <= 40 do
          {
            Map.update(wa, term, 6.0, &(&1 + 6.0)),
            Map.update(da, term, min_doc_freq, &max(&1, min_doc_freq)),
            MapSet.put(es, term)
          }
        else
          {wa, da, es}
        end
      end)

    filtered =
      weights
      |> Enum.flat_map(fn {term, w} ->
        if MapSet.member?(curated, term) or
             MapSet.member?(extra_set, term) or
             String.starts_with?(term, "#") or
             Map.get(doc_freqs, term, 0) >= min_doc_freq do
          idf = idf_weight(term, curated, extra_set, corpus_df, corpus_size)
          [{term, :math.log(1.0 + w) * idf}]
        else
          []
        end
      end)
      |> Enum.reject(fn {_term, w} -> w <= 0.0 end)
      |> Enum.sort_by(fn {term, w} -> {-w, term} end)
      |> Enum.take(max_terms)
      |> Map.new()

    normalise(filtered)
  end

  @doc """
  True when `term` is a clean displayable topic/keyword (not a stopword or
  username-like alphanumeric token).
  """
  @spec clean_term?(String.t()) :: boolean()
  def clean_term?(term) when is_binary(term) do
    valid_term?(term, MapSet.new(Topic.topics()), all_stopwords())
  end

  def clean_term?(_), do: false

  defp extract_keywords(cleaned_text, limit) do
    stopwords = all_stopwords()

    cleaned_text
    |> Language.tokenize()
    |> Enum.reject(fn token ->
      String.length(token) < @min_term_length or
        has_digit?(token) or
        MapSet.member?(stopwords, token)
    end)
    |> Enum.frequencies()
    |> Enum.sort_by(fn {term, count} -> {-count, term} end)
    |> Enum.take(limit)
    |> Enum.map(fn {term, _count} -> term end)
  end

  defp valid_term?(term, curated, stopwords) when is_binary(term) do
    cond do
      MapSet.member?(curated, term) ->
        true

      String.starts_with?(term, "#") ->
        bare = String.trim_leading(term, "#")
        String.length(bare) >= 2 and not numeric?(bare)

      true ->
        String.length(term) >= @min_term_length and
          not has_digit?(term) and
          not MapSet.member?(stopwords, term)
    end
  end

  defp valid_term?(_, _, _), do: false

  defp idf_weight(term, curated, extra_set, %{} = corpus_df, corpus_size)
       when corpus_size >= 10 do
    if MapSet.member?(curated, term) or MapSet.member?(extra_set, term) do
      1.0
    else
      df = Map.get(corpus_df, term, 0)

      if df / corpus_size > 0.35 do
        # Generic word shared by >35% of actors: heavily suppress.
        0.15
      else
        :math.log((corpus_size + 1) / (df + 1)) + 0.5
      end
    end
  end

  defp idf_weight(_term, _curated, _extra_set, _corpus_df, _corpus_size), do: 1.0

  defp decode_entities(text) do
    text
    |> String.replace("&amp;", "&")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&apos;", "'")
    |> String.replace("&nbsp;", " ")
    |> String.replace(~r/&[a-z#0-9]+;/i, " ")
  end

  defp all_stopwords do
    lang_words =
      Language.languages()
      |> Enum.flat_map(&Language.stopwords/1)
      |> MapSet.new()

    MapSet.union(lang_words, @extra_stopwords)
  end

  defp numeric?(token), do: Regex.match?(~r/^\d+$/u, token)
  defp has_digit?(token), do: Regex.match?(~r/\d/u, token)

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
