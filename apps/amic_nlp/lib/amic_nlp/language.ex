defmodule AmicNlp.Language do
  @moduledoc """
  Language identification by stopword frequency.

  Pure Elixir with no external dependencies, per the Phase 2 decision (LSA /
  hash-based vectors rather than a local embedding model).

  ## Why stopwords

  Function words ("the", "and", "el", "la", "der", "die") are the highest-signal
  feature for language ID on short text. They are far more reliable than
  character n-grams for the 20–500 word documents typical of a Fediverse post,
  and they need no training.

  ## Scope

  Catalan is included deliberately: Amic is a Catalan word, and the plan's
  target users include Catalan-speaking Fediverse communities. The language set
  is extensible via `:languages` on `detect/2`.

  ## Limitations

  This is a heuristic, not a classifier. It returns `{:error, :undetermined}`
  rather than guessing when no language scores above the threshold, because a
  wrong language tag is worse than no tag — it would hard-filter the wrong
  actors out of suggestions.
  """

  @type lang :: String.t()

  # Function words, chosen for high frequency and low cross-language overlap.
  @stopwords %{
    "en" =>
      ~w(the and of to in is that it for you with this but be have are was not on his her they),
    "ca" =>
      ~w(el la els les i de que en un una és amb per no es al del dels aquest aquesta també),
    "es" => ~w(el la los las y de que en un una es con por no se al del más pero como muy),
    "fr" => ~w(le la les et de que en un une est avec pour pas dans ce qui sur au des du),
    "de" => ~w(der die das und ist nicht mit ein eine zu den von sich auf für wird sind),
    "it" => ~w(il lo la gli le e di che in un una è con per non si al del più come),
    "pt" => ~w(o a os as e de que em um uma é com por não se do da dos das mais como),
    "ru" =>
      ~w(и в не на я что он с как а то все она так его но да ты к у же вы за бы по только её мне было вот от меня ещё нет о из ему теперь когда даже ну ли если уже или ни быть был него до вас опять уж вам ведь там потом себя ничего ей может они тут где есть надо ней для мы тебя их чем была сам чтоб без чего раз тоже себе под будет тогда кто этот того потому этого какой здесь этом один почти мой тем чтобы сейчас были куда зачем всех никогда можно при после над больше тот через эти нас про всего них много эту моя хорошо свою этой перед иногда лучше чуть том нельзя такой им более всегда конечно всю между)
  }

  @default_threshold 0.15

  @doc """
  Detect the dominant language of `text`.

  Returns `{:ok, lang, confidence}` where confidence is the winning language's
  share of recognised stopwords, or `{:error, :undetermined}` when the text has
  too little signal.

  ## Options

    * `:threshold` — minimum confidence to accept (default `0.15`)
    * `:languages` — restrict to these language codes
  """
  @spec detect(String.t(), keyword()) ::
          {:ok, lang(), float()} | {:error, :undetermined | :empty}
  def detect(text, opts \\ [])

  def detect(text, _opts) when text in [nil, ""], do: {:error, :empty}

  def detect(text, opts) when is_binary(text) do
    threshold = Keyword.get(opts, :threshold, @default_threshold)
    languages = Keyword.get(opts, :languages, Map.keys(@stopwords))

    scores =
      text
      |> tokenize()
      |> score_languages(languages)

    total = scores |> Map.values() |> Enum.sum()

    if total == 0 do
      {:error, :undetermined}
    else
      {lang, count} =
        scores
        |> Enum.sort_by(fn {lang, c} -> {-c, lang} end)
        |> hd()

      confidence = count / total

      if confidence >= threshold do
        {:ok, lang, confidence}
      else
        {:error, :undetermined}
      end
    end
  end

  @doc """
  All languages this module can recognise.
  """
  @spec languages() :: [lang()]
  def languages, do: @stopwords |> Map.keys() |> Enum.sort()

  @doc """
  The stopword list for a language, or `[]` if unknown.
  """
  @spec stopwords(lang()) :: [String.t()]
  def stopwords(lang), do: Map.get(@stopwords, lang, [])

  @doc """
  Split text into lowercase word tokens.

  Strips URLs, mentions, and hashtag sigils first — a post's links say nothing
  about its language, and `#rust` should count as "rust", not "#rust".
  """
  @spec tokenize(String.t()) :: [String.t()]
  def tokenize(text) when is_binary(text) do
    text
    |> String.replace(~r/<[^>]+>/, " ")
    |> String.replace(~r/&[a-z#0-9]+;/i, " ")
    |> String.downcase()
    |> String.replace(~r/https?:\/\/\S+/, " ")
    |> String.replace(~r/@[\w.]+/, " ")
    |> String.replace("#", "")
    |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
  end

  defp score_languages(tokens, languages) do
    sets = Map.new(languages, fn lang -> {lang, MapSet.new(stopwords(lang))} end)

    Enum.reduce(tokens, Map.new(languages, &{&1, 0}), fn token, acc ->
      Enum.reduce(sets, acc, fn {lang, set}, inner ->
        if MapSet.member?(set, token) do
          Map.update(inner, lang, 1, &(&1 + 1))
        else
          inner
        end
      end)
    end)
  end
end
