defmodule AmicCore.Explain do
  @moduledoc """
  Why an account was **not** suggested.

  A recommender that only says "here are ten names" is impossible to debug and
  hard to trust. When a user asks "why isn't Bob in my suggestions?", the honest
  answer is usually one of a handful of concrete reasons — and every one of them
  is already known to the ranking code, which currently discards it.

  This module recovers those reasons.

  ## The reasons

  | Reason | Meaning |
  |---|---|
  | `:self` | It is the person of interest |
  | `:opted_out` | They opted out of Amic entirely |
  | `:not_discoverable` | They set `discoverable: false` |
  | `:inactive` | They appear dormant |
  | `:unknown_actor` | Not in the graph at all |
  | `:already_followed` | The seed already subscribes to them |
  | `:language_mismatch` | They post in none of the requested languages |
  | `:subject_mismatch` | Their profile misses every requested subject |
  | `:excluded` | Explicitly excluded by the caller |
  | `:not_reachable` | No path from the seed in the walked neighbourhood |
  | `:below_cutoff` | Reachable, but outside the result limit |

  ## Why this lives in `amic_core`

  These are domain rules, not presentation. Keeping them next to `Graph` and
  `Walk` means the explanation cannot drift from the behaviour it describes —
  the same functions decide and explain.
  """

  alias AmicCore.Graph

  @type reason ::
          :self
          | :opted_out
          | :not_discoverable
          | :inactive
          | :unknown_actor
          | :already_followed
          | :language_mismatch
          | :subject_mismatch
          | :excluded
          | :not_reachable
          | :below_cutoff

  @type explanation :: %{
          actor: String.t(),
          suggested?: boolean(),
          reason: reason() | nil,
          message: String.t()
        }

  @doc """
  Explain why `actor` is or is not in the suggestions for `seed`.

  Returns a map with `:suggested?` (whether it would appear), `:reason` (the
  first blocking reason, or `nil` when suggested) and a human-readable
  `:message`.

  ## Options

    * `:langs` — the requested languages, as passed to `Walk.rank/3`
    * `:subjects` — the requested subjects
    * `:exclude` — actors explicitly excluded by the caller
    * `:candidates` — the walk's results, when the caller already has them.
      Without this, `:not_reachable` and `:below_cutoff` cannot be distinguished
      and are reported as `:not_reachable`.
  """
  @spec why_not(Graph.t(), String.t(), String.t(), keyword()) :: explanation()
  def why_not(%Graph{} = graph, seed, actor, opts \\ []) do
    reason = first_blocking_reason(graph, seed, actor, opts)

    %{
      actor: actor,
      suggested?: is_nil(reason),
      reason: reason,
      message: message(reason, actor)
    }
  end

  @doc """
  Explain several actors at once, preserving order.
  """
  @spec why_not_many(Graph.t(), String.t(), [String.t()], keyword()) :: [explanation()]
  def why_not_many(%Graph{} = graph, seed, actors, opts \\ []) do
    Enum.map(actors, &why_not(graph, seed, &1, opts))
  end

  @doc """
  The first reason `actor` is blocked, or `nil` if it would be suggested.

  Ordered from most fundamental to least: an actor who opted out is not also
  "language mismatched", even if both are true.
  """
  @spec first_blocking_reason(Graph.t(), String.t(), String.t(), keyword()) :: reason() | nil
  def first_blocking_reason(%Graph{} = graph, seed, actor, opts \\ []) do
    langs = Keyword.get(opts, :langs, [])
    subjects = Keyword.get(opts, :subjects, [])
    exclude = Keyword.get(opts, :exclude, [])

    cond do
      actor == seed ->
        :self

      actor in exclude ->
        :excluded

      not Map.has_key?(graph.actors, actor) ->
        :unknown_actor

      not Graph.suggestable?(graph, actor) ->
        unsuggestable_reason(graph, actor)

      MapSet.member?(MapSet.new(Graph.out_neighbours(graph, seed, :social)), actor) ->
        :already_followed

      not lang_match?(graph, actor, langs) ->
        :language_mismatch

      not subject_match?(graph, actor, subjects) ->
        :subject_mismatch

      not reachable?(graph, seed, actor, opts) ->
        :not_reachable

      below_cutoff?(actor, opts) ->
        :below_cutoff

      true ->
        nil
    end
  end

  # `Graph.suggestable?/2` collapses three distinct reasons; recover which.
  defp unsuggestable_reason(graph, actor) do
    case Map.get(graph.actors, actor) do
      %Graph.Actor{opted_out: true} -> :opted_out
      %Graph.Actor{discoverable: false} -> :not_discoverable
      %Graph.Actor{active?: false} -> :inactive
      _ -> :unknown_actor
    end
  end

  defp lang_match?(_graph, _actor, []), do: true

  defp lang_match?(graph, actor, langs) do
    case Map.get(graph.actors, actor) do
      nil -> false
      %Graph.Actor{langs: actor_langs} -> Enum.any?(actor_langs, &(&1 in langs))
    end
  end

  # Mirrors `Walk`'s rule: an actor with no topic profile satisfies the subject
  # criterion, because absence of a profile is missing evidence rather than
  # negative evidence.
  defp subject_match?(_graph, _actor, []), do: true

  defp subject_match?(graph, actor, subjects) do
    case Map.get(graph.actors, actor) do
      nil -> false
      %Graph.Actor{topics: topics} when map_size(topics) == 0 -> true
      %Graph.Actor{topics: topics} -> Enum.any?(subjects, &Map.has_key?(topics, &1))
    end
  end

  # Without the walk's results we cannot tell "unreachable" from "ranked below
  # the cutoff", so the caller passing `:candidates` is what makes the two
  # distinguishable.
  defp reachable?(_graph, _seed, actor, opts) do
    case Keyword.get(opts, :candidates) do
      nil -> true
      candidates -> Enum.any?(candidates, fn {id, _score} -> id == actor end)
    end
  end

  defp below_cutoff?(actor, opts) do
    case Keyword.get(opts, :candidates) do
      nil ->
        false

      candidates ->
        limit = Keyword.get(opts, :limit, 200)
        ids = candidates |> Enum.take(limit) |> Enum.map(&elem(&1, 0))
        not Enum.member?(ids, actor)
    end
  end

  defp message(nil, actor), do: "#{actor} is in your suggestions."
  defp message(:self, _actor), do: "That is you."
  defp message(:excluded, actor), do: "#{actor} was explicitly excluded from this request."

  defp message(:unknown_actor, actor),
    do: "#{actor} is not in the graph — it may not have been crawled."

  defp message(:opted_out, actor), do: "#{actor} opted out of Amic."
  defp message(:not_discoverable, actor), do: "#{actor} is not marked discoverable."
  defp message(:inactive, actor), do: "#{actor} appears inactive."

  defp message(:already_followed, actor), do: "You already follow #{actor}."

  defp message(:language_mismatch, actor),
    do: "#{actor} posts in none of the requested languages."

  defp message(:subject_mismatch, actor),
    do: "#{actor}'s subjects do not overlap the ones you asked for."

  defp message(:not_reachable, actor),
    do: "#{actor} is not reachable from you in the crawled graph."

  defp message(:below_cutoff, actor),
    do: "#{actor} is reachable but ranked below the result limit."
end
