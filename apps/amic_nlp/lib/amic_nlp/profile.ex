defmodule AmicNlp.Profile do
  @moduledoc """
  Builds an actor's semantic profile from their posts.

  An actor's topic vector is the merged, normalised topic vectors of their
  recent posts, with language tags collected alongside.

  ## Why merge rather than concatenate

  Merging per-post vectors (each already L2-normalised) weights every post
  equally regardless of length. Concatenating all text first would let one long
  post dominate the profile. For a suggestion engine, "what does this person
  usually talk about" is the right question, not "what did they write most of".

  ## Recency

  `:recency_half_life_days` optionally down-weights older posts, so a profile
  reflects current interests rather than a decade of history. Disabled by
  default because Phase 2 corpora are small and a stale-but-strong signal beats
  a noisy recent one.
  """

  alias AmicNlp.{Language, Topic}

  @type post :: %{
          required(:text) => String.t(),
          optional(:published_at) => DateTime.t()
        }

  @type profile :: %{
          topics: Topic.vector(),
          langs: [String.t()],
          post_count: non_neg_integer()
        }

  @doc """
  Build a profile from a list of posts.

  ## Options

    * `:recency_half_life_days` — down-weight older posts (default `nil`)
    * `:now` — reference time for recency weighting (default `DateTime.utc_now/0`)
    * `:min_lang_confidence` — drop posts below this language confidence
      (default `0.0`, i.e. keep all)
  """
  @spec build([post()], keyword()) :: profile()
  def build(posts, opts \\ []) when is_list(posts) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    half_life = Keyword.get(opts, :recency_half_life_days)
    min_conf = Keyword.get(opts, :min_lang_confidence, 0.0)

    {vectors, langs} =
      Enum.reduce(posts, {[], []}, fn post, {vecs, langs} ->
        text = Map.get(post, :text) || ""

        # Language and topic are independent signals: a post can be clearly
        # English while mentioning no topic Amic recognises, and it should
        # still contribute its language to the profile.
        langs = collect_langs(text, min_conf) ++ langs

        case Topic.extract(text) do
          empty when map_size(empty) == 0 ->
            {vecs, langs}

          vector ->
            weight = recency_weight(post, now, half_life)
            scaled = Map.new(vector, fn {t, w} -> {t, w * weight} end)
            {[scaled | vecs], langs}
        end
      end)

    %{
      topics: Topic.merge(vectors),
      langs: langs |> Enum.frequencies() |> top_langs(),
      post_count: length(posts)
    }
  end

  defp collect_langs(text, min_conf) do
    case Language.detect(text) do
      {:ok, lang, conf} when conf >= min_conf -> [lang]
      _ -> []
    end
  end

  # Keep languages that make up a meaningful share, most frequent first.
  defp top_langs(frequencies) when map_size(frequencies) == 0, do: []

  defp top_langs(frequencies) do
    total = frequencies |> Map.values() |> Enum.sum()

    frequencies
    |> Enum.filter(fn {_lang, count} -> count / total >= 0.2 end)
    |> Enum.sort_by(fn {lang, count} -> {-count, lang} end)
    |> Enum.map(fn {lang, _} -> lang end)
  end

  defp recency_weight(_post, _now, nil), do: 1.0

  defp recency_weight(post, now, half_life_days) do
    case Map.get(post, :published_at) do
      nil ->
        1.0

      published ->
        age_days = max(DateTime.diff(now, published, :day), 0)
        :math.pow(0.5, age_days / half_life_days)
    end
  end
end
