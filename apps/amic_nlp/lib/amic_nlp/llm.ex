defmodule AmicNlp.Llm do
  @moduledoc """
  Behaviour for plugging an external LLM into Amic.

  Amic works **fully without any LLM configured**. The default implementation
  (`AmicNlp.Llm.Null`) returns `{:error, :not_configured}` for every call, and
  every caller treats that as "no LLM available" rather than as a failure.

  ## Why a behaviour rather than a hard dependency

  LLM providers churn. A behaviour means the choice of provider is a config
  value, not a code change, and the rest of Amic never learns which one is in
  use.

  ## What Amic uses an LLM for

  Only **grouping and analysis** — never ranking:

    * `group_subjects/2` — cluster free-form subject terms into coherent topic
      labels, so `amic:subjects` can be matched against a vocabulary a human
      would recognise;
    * `summarise_group/2` — describe a cluster of actors in one sentence, for
      display alongside suggestions;
    * `analyse_profile/2` — infer subject terms from post text when the curated
      lexicon has no coverage.

  Ranking deliberately stays deterministic and local. An LLM in the ranking path
  would make results non-reproducible, which the ranking engine's contract
  forbids.

  ## Contract

  Every callback returns `{:ok, result}` or `{:error, reason}`. Implementations
  MUST NOT raise on provider failure; a network error is an `{:error, _}`.
  """

  @typedoc "A free-form subject term, lowercase."
  @type subject :: String.t()

  @typedoc "A group of related subjects with a human-readable label."
  @type group :: %{
          label: String.t(),
          subjects: [subject()],
          description: String.t() | nil
        }

  @doc """
  Group free-form subject terms into coherent clusters.

  Given `["rust", "cargo", "elixir", "phoenix", "sourdough"]`, a good
  implementation might return groups labelled "systems programming",
  "web development", and "baking".
  """
  @callback group_subjects(subjects :: [subject()], opts :: keyword()) ::
              {:ok, [group()]} | {:error, term()}

  @doc """
  Summarise a group of actors in one sentence.

  `actors` is a list of `%{id: String.t(), topics: [subject()]}`.
  """
  @callback summarise_group(actors :: [map()], opts :: keyword()) ::
              {:ok, String.t()} | {:error, term()}

  @doc """
  Infer subject terms from post text.

  Used as a fallback when the curated lexicon in `AmicNlp.Topic` has no
  coverage for a piece of text.
  """
  @callback analyse_profile(text :: String.t(), opts :: keyword()) ::
              {:ok, [subject()]} | {:error, term()}

  @doc """
  Summarise an actor's recent posts into a concise one-sentence description
  and 3-6 normalised topic tags.
  """
  @callback summarise_profile(text :: String.t(), opts :: keyword()) ::
              {:ok, %{summary: String.t(), topics: [subject()]}} | {:error, term()}

  @optional_callbacks [summarise_profile: 2]

  @doc """
  Whether this implementation is usable.

  Callers SHOULD check this before calling other callbacks, so that a
  misconfiguration is reported once rather than per request.
  """
  @callback available?() :: boolean()

  @doc """
  The configured implementation.

  Defaults to `AmicNlp.Llm.Null`, so an unconfigured Amic behaves identically to
  one that has explicitly disabled the LLM.
  """
  @spec impl() :: module()
  def impl do
    Application.get_env(:amic_nlp, :llm, AmicNlp.Llm.Null)
  end

  @doc """
  Whether an LLM is configured and usable.
  """
  @spec available?() :: boolean()
  def available? do
    impl().available?()
  end

  @doc """
  Group subjects, falling back to a single ungrouped bucket when no LLM is
  available.

  The fallback is deliberate: callers get a usable grouping shape either way, so
  they never need to branch on LLM availability.
  """
  @spec group_subjects([subject()], keyword()) :: {:ok, [group()]}
  def group_subjects(subjects, opts \\ [])

  def group_subjects([], _opts), do: {:ok, []}

  def group_subjects(subjects, opts) do
    case impl().group_subjects(subjects, opts) do
      {:ok, groups} ->
        {:ok, groups}

      {:error, _reason} ->
        {:ok, [%{label: "all", subjects: subjects, description: nil}]}
    end
  end

  @doc """
  Summarise a group of actors, returning `nil` when no LLM is available.
  """
  @spec summarise_group([map()], keyword()) :: {:ok, String.t() | nil}
  def summarise_group(actors, opts \\ []) do
    case impl().summarise_group(actors, opts) do
      {:ok, summary} -> {:ok, summary}
      {:error, _reason} -> {:ok, nil}
    end
  end

  @doc """
  Infer subjects from text, returning an empty list when no LLM is available.
  """
  @spec analyse_profile(String.t(), keyword()) :: {:ok, [subject()]}
  def analyse_profile(text, opts \\ []) do
    case impl().analyse_profile(text, opts) do
      {:ok, subjects} -> {:ok, subjects}
      {:error, _reason} -> {:ok, []}
    end
  end

  @doc """
  Summarise an actor's recent posts into `%{summary: String.t(), topics: [subject()]}`.

  Returns `{:error, :not_configured}` when no LLM is configured or the adapter
  does not implement `summarise_profile/2`.
  """
  @spec summarise_profile(String.t(), keyword()) ::
          {:ok, %{summary: String.t(), topics: [subject()]}} | {:error, term()}
  def summarise_profile(text, opts \\ [])

  def summarise_profile(text, opts) when is_binary(text) do
    mod = impl()

    if Code.ensure_loaded?(mod) and function_exported?(mod, :summarise_profile, 2) do
      mod.summarise_profile(text, opts)
    else
      {:error, :not_configured}
    end
  end

  def summarise_profile(_, _opts), do: {:error, :invalid_text}
end
