defmodule AmicNlp.Topic do
  @moduledoc """
  Topic vector extraction by term frequency over a curated topic lexicon.

  Per the Phase 2 decision: hash-based / LSA-style vectors in pure Elixir, no
  external embedding model. The result is a sparse `%{topic => weight}` map that
  slots directly into `AmicCore.Graph.Actor.topics` and feeds the semantic layer
  of the graph.

  ## Why a lexicon rather than LSA proper

  True LSA needs a term-document matrix and an SVD — expensive to maintain and
  hard to keep deterministic as the corpus grows. A curated lexicon of topic
  terms gives most of the benefit at a fraction of the complexity:

    * **Deterministic** — same text always yields the same vector, which the
      ranking engine requires.
    * **Interpretable** — a topic is a word you can read, so explanations say
      "posts about rust" rather than "dimension 47".
    * **Incremental** — adding a topic is a one-line change, not a re-fit.

  The lexicon is intentionally small and extensible. `topics/0` exposes it so
  operators can see exactly what Amic recognises.

  ## Weighting

  Raw term counts are damped with `log(1 + count)` so a single repeated word
  cannot dominate, then the vector is L2-normalised so cosine similarity in
  `AmicCore.Score` is well-behaved regardless of post length.
  """

  @type vector :: %{String.t() => float()}

  # topic => terms that indicate it. Terms are matched after tokenisation.
  @lexicon %{
    "rust" => ~w(rust cargo crates borrow rustlang раст),
    "elixir" => ~w(elixir ecto phoenix beam otp erlang genserver эликсир эрланг),
    "fediverse" => ~w(
      fediverse mastodon activitypub pleroma misskey fedi instance bluesky lemmy peertube pixelfed
      федиверс мастодон инстанс
    ),
    "lisp" => ~w(lisp scheme clojure racket sexp emacs лисп),
    "software" => ~w(
      programming coding compiler compilers git github gitlab python javascript typescript golang
      backend frontend devops kubernetes docker postgres sql database api microservices
      программирование разработка разработчик компилятор бэкенд фронтенд девопс кубернетес докер
    ),
    "linux" => ~w(
      linux kernel archlinux debian ubuntu nixos fedora bsd unix gnome kde systemd foss opensource
      линукс опенсорс дебиан убунту
    ),
    "ai" => ~w(
      llm llms openai deepseek claude gemini chatgpt neural transformer machinelearning
      нейросеть нейросети промпт
    ),
    "infosec" => ~w(
      infosec cybersecurity vulnerability exploit malware pentest cve firewall
      кибербезопасность уязвимость эксплойт
    ),
    "hardware" => ~w(
      hardware electronics arduino raspberry esp32 cpu gpu keyboard thinkpad synth
      электроника процессор видеокарта клавиатура паяльник
    ),
    "music" => ~w(
      music album band guitar song concert listening spotify vinyl jazz metal synthwave
      музыка альбом песня концерт гитара винил джаз
    ),
    "cooking" => ~w(
      cooking recipe kitchen bake bread pasta food dinner coffee tea wine
      готовка рецепт кухня еда кофе выпечка ужин
    ),
    "photography" => ~w(
      photography camera lens aperture photo shot iso fujifilm leica analog
      фотография камера объектив снимок плёнка пленка
    ),
    "math" => ~w(
      math mathematics theorem proof lemma algebra topology calculus
      математика теорема алгебра топология геометрия
    ),
    "politics" => ~w(
      politics election vote policy government parliament democracy geopolitics
      политика выборы правительство государство власть санкции
    ),
    "history" => ~w(
      history historical archive medieval empire century archaeology museum
      история исторический архив музей археология
    ),
    "climate" => ~w(
      climate carbon emissions warming renewable solar ecology wildlife
      климат экология энергетика потепление
    ),
    "privacy" => ~w(
      privacy encryption surveillance gdpr tracker security vpn
      приватность шифрование безопасность
    ),
    "accessibility" => ~w(accessibility a11y screenreader wcag alttext доступность),
    "gaming" => ~w(
      gaming game games steam console rpg speedrun nintendo playstation tabletop
      игры гейминг стим консоль настолки
    ),
    "books" => ~w(
      book books novel reading author fiction library poetry literature
      книга книги роман чтение литература библиотека стихи
    ),
    "movies" => ~w(
      movie movies cinema film director series anime theater
      кино фильм фильмы сериал сериалы режиссёр режиссер аниме
    ),
    "science" => ~w(
      science research paper study experiment physics biology chemistry genetics neuroscience
      наука физика биология химия исследование учёные ученые
    ),
    "space" => ~w(
      space astronomy telescope galaxy rocket nasa esa cosmos cosmology orbit
      космос астрономия телескоп ракета орбита галактика
    ),
    "art" => ~w(
      art drawing painting sketch illustration design typography architecture
      искусство рисунок живопись дизайн иллюстрация архитектура
    ),
    "travel" => ~w(
      travel trip flight train hiking mountains bicycle cycling
      путешествие путешествия поезд горы поход велосипед
    ),
    "economics" => ~w(
      economics economy finance market inflation startup business investing
      экономика финансы рынок бизнес стартап инвестиции инфляция
    ),
    "linguistics" => ~w(
      linguistics language grammar translation etymology dialect
      лингвистика грамматика этимология перевод
    )
  }

  # Terms too common to signal a topic on their own.
  @stoplist ~w(the and for with this that from have been will your about)

  @doc """
  Extract a normalised topic vector from `text`.

  Returns a sparse map of `%{topic => weight}` with L2 norm 1.0, or an empty
  map when no known topic terms appear.
  """
  @spec extract(String.t()) :: vector()
  def extract(text) when is_binary(text) do
    counts =
      text
      |> AmicNlp.Language.tokenize()
      |> Enum.reject(&(&1 in @stoplist))
      |> Enum.frequencies()
      |> score()

    normalise(counts)
  end

  def extract(_), do: %{}

  @doc """
  Merge several topic vectors into one, re-normalising the result.

  Used to build an actor's topic profile from their posts.
  """
  @spec merge([vector()]) :: vector()
  def merge(vectors) when is_list(vectors) do
    vectors
    |> Enum.reduce(%{}, fn vec, acc ->
      Enum.reduce(vec, acc, fn {topic, weight}, inner ->
        Map.update(inner, topic, weight, &(&1 + weight))
      end)
    end)
    |> normalise()
  end

  @doc """
  Cosine similarity between two topic vectors, in `0.0..1.0`.

  Returns `0.0` if either vector is empty.
  """
  @spec similarity(vector(), vector()) :: float()
  def similarity(a, b) when is_map(a) and is_map(b) do
    dot = Enum.reduce(a, 0.0, fn {topic, w}, acc -> acc + w * Map.get(b, topic, 0.0) end)
    na = :math.sqrt(Enum.reduce(a, 0.0, fn {_t, w}, acc -> acc + w * w end))
    nb = :math.sqrt(Enum.reduce(b, 0.0, fn {_t, w}, acc -> acc + w * w end))

    if na == 0.0 or nb == 0.0, do: 0.0, else: dot / (na * nb)
  end

  @doc """
  The topics this module recognises, sorted.
  """
  @spec topics() :: [String.t()]
  def topics, do: @lexicon |> Map.keys() |> Enum.sort()

  @doc """
  The terms that indicate `topic`, or `[]` if unknown.
  """
  @spec terms(String.t()) :: [String.t()]
  def terms(topic), do: Map.get(@lexicon, topic, [])

  # Map term frequencies to topic counts.
  defp score(frequencies) do
    Enum.reduce(frequencies, %{}, fn {term, count}, acc ->
      case topic_for(term) do
        nil -> acc
        topic -> Map.update(acc, topic, count, &(&1 + count))
      end
    end)
  end

  # Reverse index, built once at compile time for O(1) lookup.
  @term_to_topic for {topic, terms} <- @lexicon,
                     term <- terms,
                     into: %{},
                     do: {term, topic}

  defp topic_for(term), do: Map.get(@term_to_topic, term)

  # log-damp each count, then L2-normalise.
  defp normalise(counts) when map_size(counts) == 0, do: %{}

  defp normalise(counts) do
    damped = Map.new(counts, fn {topic, count} -> {topic, :math.log(1 + count)} end)
    norm = :math.sqrt(Enum.reduce(damped, 0.0, fn {_t, w}, acc -> acc + w * w end))

    if norm == 0.0 do
      %{}
    else
      Map.new(damped, fn {topic, w} -> {topic, w / norm} end)
    end
  end
end
