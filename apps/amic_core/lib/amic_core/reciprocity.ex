defmodule AmicCore.Reciprocity do
  @moduledoc """
  Suggestions from existing one-way relationships: accounts that already follow
  you, which you do not follow back.

  This is the cheapest and highest-conversion suggestion type there is. The
  person has already expressed interest — they subscribed to you — so the only
  question is whether you noticed. No graph walk, no topic model, no inference:
  the edge exists, it just points one way.

  ## Why it is separate from the main ranking

  `AmicCore.Score` weights mutual subscriptions highly, but a one-way inbound
  follow is a *different* signal: not "you have things in common" but "they
  already chose you". Mixing it into the same weighted sum would bury it under
  weaker signals from accounts you have no relationship with.

  ## Ordering

  Candidates are ordered by how much evidence of interest exists:

    1. **follows you** — the base case, every candidate has this
    2. **interacted with you** — replies, boosts, mentions, which is stronger
       than a bare follow
    3. **shares your subjects** — a mild tiebreaker, so the list is not arbitrary

  ## Exclusions

  The same rules as everywhere else: the seed itself, opted-out and
  non-discoverable actors, and the language filter. An account that already
  follows you is never excluded for being "too similar" — that similarity is
  the point.
  """

  alias AmicCore.Graph

  @default_limit 20

  @doc """
  Find accounts that follow `seed` without being followed back.

  Returns `[{actor_id, score, reasons}]` sorted by descending score, in the same
  shape as `AmicCore.Score.rerank/4` so callers can render them identically.

  ## Options

    * `:limit` — max results (default `#{@default_limit}`)
    * `:langs` — hard language filter, as elsewhere
  """
  @spec suggest(Graph.t(), String.t(), keyword()) :: [{String.t(), float(), [String.t()]}]
  def suggest(%Graph{} = graph, seed, opts \\ []) do
    limit = max(Keyword.get(opts, :limit, @default_limit), 0)
    langs = Keyword.get(opts, :langs, [])

    seed_follows = MapSet.new(Graph.out_neighbours(graph, seed, :social))

    scored =
      for actor <- candidates(graph, seed, seed_follows),
          Graph.suggestable?(graph, actor),
          lang_match?(graph, actor, langs) do
        {actor, score(graph, seed, actor), explain(graph, seed, actor)}
      end

    scored
    |> Enum.sort_by(fn {actor, score, _} -> {-score, actor} end)
    |> Enum.take(limit)
  end

  @doc """
  The actors that follow `seed` without being followed back.

  Exposed separately so callers can count them without scoring.
  """
  @spec pending(Graph.t(), String.t()) :: [String.t()]
  def pending(%Graph{} = graph, seed) do
    seed_follows = MapSet.new(Graph.out_neighbours(graph, seed, :social))

    graph
    |> candidates(seed, seed_follows)
    |> Enum.filter(&Graph.suggestable?(graph, &1))
  end

  defp candidates(graph, seed, seed_follows) do
    graph
    |> Graph.in_neighbours(seed, :social)
    |> Enum.reject(&(&1 == seed or MapSet.member?(seed_follows, &1)))
    |> Enum.uniq()
    |> Enum.sort()
  end

  # A base score for the follow, plus interaction and subject overlap as
  # tiebreakers. Deliberately simple: the follow itself carries most of the
  # signal, and dressing it up with weights would obscure that.
  defp score(graph, seed, actor) do
    base = 1.0
    interaction = interaction_strength(graph, seed, actor)
    topic = topic_overlap(graph, seed, actor)

    base + interaction + topic * 0.25
  end

  defp interaction_strength(graph, seed, actor) do
    forward = Map.get(graph.edges, {seed, actor})
    backward = Map.get(graph.edges, {actor, seed})

    [forward, backward]
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(0.0, fn edge, acc -> acc + Map.get(edge.layers, :interaction, 0.0) end)
    |> min(1.0)
  end

  defp topic_overlap(graph, seed, actor) do
    with %Graph.Actor{topics: a} when map_size(a) > 0 <- Map.get(graph.actors, seed),
         %Graph.Actor{topics: b} when map_size(b) > 0 <- Map.get(graph.actors, actor) do
      cosine(a, b)
    else
      _ -> 0.0
    end
  end

  # Local cosine rather than a call into `AmicNlp`: `amic_core` is the bottom of
  # the dependency graph and must not depend on the NLP layer.
  defp cosine(a, b) do
    dot =
      Enum.reduce(a, 0.0, fn {topic, weight}, acc -> acc + weight * Map.get(b, topic, 0.0) end)

    na = :math.sqrt(Enum.reduce(a, 0.0, fn {_t, w}, acc -> acc + w * w end))
    nb = :math.sqrt(Enum.reduce(b, 0.0, fn {_t, w}, acc -> acc + w * w end))

    if na == 0.0 or nb == 0.0, do: 0.0, else: dot / (na * nb)
  end

  defp lang_match?(_graph, _actor, []), do: true

  defp lang_match?(graph, actor, langs) do
    case Map.get(graph.actors, actor) do
      nil -> false
      %Graph.Actor{langs: actor_langs} -> Enum.any?(actor_langs, &(&1 in langs))
    end
  end

  defp explain(graph, seed, actor) do
    reasons = ["follows you, but you do not follow back"]

    reasons =
      if interaction_strength(graph, seed, actor) > 0.0 do
        ["you have interacted before" | reasons]
      else
        reasons
      end

    reasons =
      case topic_overlap(graph, seed, actor) do
        overlap when overlap > 0.3 ->
          ["posts about " <> shared_topics(graph, seed, actor) | reasons]

        _ ->
          reasons
      end

    Enum.reverse(reasons)
  end

  defp shared_topics(graph, seed, actor) do
    with %Graph.Actor{topics: a} <- Map.get(graph.actors, seed),
         %Graph.Actor{topics: b} <- Map.get(graph.actors, actor) do
      a
      |> Map.keys()
      |> Enum.filter(&Map.has_key?(b, &1))
      |> Enum.sort()
      |> case do
        [] -> "similar things"
        topics -> Enum.join(topics, ", ")
      end
    else
      _ -> "similar things"
    end
  end
end
