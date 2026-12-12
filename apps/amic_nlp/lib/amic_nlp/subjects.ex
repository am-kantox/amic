defmodule AmicNlp.Subjects do
  @moduledoc """
  Subject vocabulary handling: grouping and matching.

  Bridges the free-form `amic:subjects` terms of FEP-7e9f to the curated topic
  lexicon in `AmicNlp.Topic`, optionally using an LLM to group terms that the
  lexicon does not know.

  ## Why grouping matters

  A client may request `["rust", "cargo", "crates"]` — three terms for one
  interest. Without grouping, an actor posting only about `cargo` would match one
  of three requested subjects and score poorly. Grouping lets Amic see them as
  one interest.

  ## Degradation

  With no LLM configured, `group/2` returns a single ungrouped bucket. Matching
  still works — it just does not benefit from synonym collapsing.
  """

  alias AmicNlp.{Llm, Topic}

  @doc """
  Group subject terms into clusters.

  Terms already known to the `AmicNlp.Topic` lexicon are grouped locally by
  their canonical topic, so the common case needs no LLM at all. Only the
  unknown remainder is handed to the LLM.
  """
  @spec group([String.t()], keyword()) :: {:ok, [Llm.group()]}
  def group(subjects, opts \\ [])

  def group(subjects, opts) when is_list(subjects) do
    {known, unknown} = Enum.split_with(subjects, &known_subject?/1)

    local_groups = group_by_lexicon(known)

    cond do
      unknown == [] ->
        {:ok, local_groups}

      not Llm.available?() ->
        {:ok, local_groups ++ fallback_group(unknown)}

      true ->
        # `Llm.group_subjects/2` already degrades to a fallback bucket, so it
        # never returns an error here.
        {:ok, llm_groups} = Llm.group_subjects(unknown, opts)
        {:ok, local_groups ++ llm_groups}
    end
  end

  def group(_subjects, _opts), do: {:ok, []}

  @doc """
  Expand a requested subject set to the canonical topics it implies.

  `["cargo"]` expands to `["rust"]`, because `cargo` is a term for the `rust`
  topic. Unknown terms pass through unchanged, so they still match actors whose
  profile happens to contain that exact term.
  """
  @spec canonicalise([String.t()]) :: [String.t()]
  def canonicalise(subjects) when is_list(subjects) do
    subjects
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn term -> canonical_topic(term) || term end)
    |> Enum.uniq()
  end

  def canonicalise(_), do: []

  @doc """
  The canonical topic for a term, or `nil` if the lexicon does not know it.
  """
  @spec canonical_topic(String.t()) :: String.t() | nil
  def canonical_topic(term) when is_binary(term) do
    normalised = term |> String.trim() |> String.downcase()

    cond do
      normalised in Topic.topics() -> normalised
      true -> find_topic_for_term(normalised)
    end
  end

  def canonical_topic(_), do: nil

  @doc """
  Whether the lexicon recognises `term` as a topic or a term for one.
  """
  @spec known_subject?(String.t()) :: boolean()
  def known_subject?(term), do: canonical_topic(term) != nil

  defp find_topic_for_term(term) do
    Enum.find(Topic.topics(), fn topic -> term in Topic.terms(topic) end)
  end

  defp group_by_lexicon(terms) do
    terms
    |> Enum.group_by(&canonical_topic/1)
    |> Enum.reject(fn {topic, _} -> is_nil(topic) end)
    |> Enum.sort_by(fn {topic, _} -> topic end)
    |> Enum.map(fn {topic, members} ->
      %{label: topic, subjects: Enum.uniq(members), description: nil}
    end)
  end

  defp fallback_group(terms), do: [%{label: "other", subjects: terms, description: nil}]
end
