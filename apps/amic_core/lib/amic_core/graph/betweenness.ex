defmodule AmicCore.Graph.Betweenness do
  @moduledoc """
  Betweenness centrality over the undirected projection of the graph.

  A node has high betweenness when many shortest paths pass through it — it is a
  *bridge* between otherwise separate parts of the network.

  ## Why undirected

  Following is directed, but "who connects these communities" is a structural
  question about the network's shape. Projecting to undirected means a bridge is
  a bridge regardless of which way the arrows point, which is what makes the
  signal useful for finding accounts that span clusters.

  ## Algorithm

  Brandes' algorithm: one BFS per source, accumulating dependency. Exact
  betweenness is O(V·E), which is too slow to run per request on a large graph,
  so `top/3` samples sources rather than enumerating them. Sampling is the
  standard approximation and is accurate enough for ranking candidates — we need
  to know *which* nodes are bridges, not their precise centrality.

  ## Determinism

  Sources are chosen by a fixed stride rather than randomly, so the same graph
  always yields the same scores. This matters because the ranking engine's
  reproducibility guarantee extends to anything feeding it.
  """

  alias AmicCore.Graph

  @doc """
  Compute approximate betweenness for every node, sampling `samples` sources.

  Returns `%{actor_id => score}`, normalised so the highest score is `1.0`.
  """
  @spec scores(Graph.t(), pos_integer()) :: %{String.t() => float()}
  def scores(%Graph{} = graph, samples \\ 100) do
    adjacency = undirected_adjacency(graph)
    nodes = adjacency |> Map.keys() |> Enum.sort()

    if nodes == [] do
      %{}
    else
      sources = sample(nodes, samples)

      raw =
        Enum.reduce(sources, %{}, fn source, acc ->
          accumulate(adjacency, source, acc)
        end)

      normalise(raw)
    end
  end

  @doc """
  The `limit` highest-betweenness nodes, as `[{actor_id, score}]`.

  Excludes `exclude` so a caller can drop the seed and its existing follows.
  """
  @spec top(Graph.t(), pos_integer(), keyword()) :: [{String.t(), float()}]
  def top(%Graph{} = graph, limit, opts \\ []) do
    samples = Keyword.get(opts, :samples, 100)
    exclude = opts |> Keyword.get(:exclude, []) |> MapSet.new()

    graph
    |> scores(samples)
    |> Enum.reject(fn {actor, _} -> MapSet.member?(exclude, actor) end)
    |> Enum.sort_by(fn {actor, score} -> {-score, actor} end)
    |> Enum.take(limit)
  end

  # Undirected projection: merge both directions, summing weights so a mutual
  # follow counts once and a one-way follow still creates an edge.
  defp undirected_adjacency(%Graph{} = graph) do
    Enum.reduce(graph.edges, %{}, fn {{from, to}, edge}, acc ->
      acc
      |> add(from, to, edge.weight)
      |> add(to, from, edge.weight)
    end)
  end

  defp add(acc, from, to, weight) do
    Map.update(
      acc,
      from,
      %{to => weight},
      &Map.update(&1, to, weight, fn w -> max(w, weight) end)
    )
  end

  # A fixed stride keeps source selection deterministic while still spreading
  # across the node list.
  defp sample(nodes, samples) when length(nodes) <= samples, do: nodes

  defp sample(nodes, samples) do
    count = length(nodes)
    stride = max(div(count, samples), 1)

    nodes
    |> Enum.take_every(stride)
    |> Enum.take(samples)
  end

  # Brandes: BFS from `source`, then accumulate dependencies back up the
  # shortest-path DAG.
  defp accumulate(adjacency, source, acc) do
    {order, preds} = bfs(adjacency, source)
    delta = Map.new(order, fn node -> {node, 0.0} end)

    order
    |> Enum.reverse()
    |> Enum.reduce({delta, acc}, fn node, {delta, scores} ->
      {delta, scores} = credit(node, source, delta, scores, preds, order)
      {delta, scores}
    end)
    |> elem(1)
  end

  defp credit(node, source, delta, scores, preds, _order) do
    predecessors = Map.get(preds, node, [])
    paths = length(predecessors)

    cond do
      node == source or predecessors == [] ->
        {delta, scores}

      true ->
        share = (1.0 + Map.get(delta, node, 0.0)) / paths

        delta =
          Enum.reduce(predecessors, delta, fn pred, d ->
            Map.update(d, pred, share, &(&1 + share))
          end)

        # Undirected projection: each unordered pair is counted twice, so half
        # the accumulated dependency is the pair's contribution.
        scores = Map.update(scores, node, share / 2, &(&1 + share / 2))
        {delta, scores}
    end
  end

  # Breadth-first search recording visit order and predecessors on shortest
  # paths.
  defp bfs(adjacency, source) do
    do_bfs(adjacency, [source], MapSet.new([source]), [source], %{})
  end

  defp do_bfs(_adjacency, [], _seen, order, preds), do: {Enum.reverse(order), preds}

  defp do_bfs(adjacency, frontier, seen, order, preds) do
    {next, seen, order, preds} =
      Enum.reduce(frontier, {[], seen, order, preds}, fn node, {nxt, sn, ord, pr} ->
        neighbours = adjacency |> Map.get(node, %{}) |> Map.keys() |> Enum.sort()

        Enum.reduce(neighbours, {nxt, sn, ord, pr}, fn neighbour, {n2, s2, o2, p2} ->
          if MapSet.member?(s2, neighbour) do
            {n2, s2, o2, p2}
          else
            {[neighbour | n2], MapSet.put(s2, neighbour), [neighbour | o2],
             Map.update(p2, neighbour, [node], &[node | &1])}
          end
        end)
      end)

    do_bfs(adjacency, Enum.reverse(next), seen, order, preds)
  end

  defp normalise(scores) when map_size(scores) == 0, do: %{}

  defp normalise(scores) do
    max = scores |> Map.values() |> Enum.max()

    if max <= 0.0 do
      scores
    else
      Map.new(scores, fn {actor, score} -> {actor, score / max} end)
    end
  end
end
