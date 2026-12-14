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
      initial = Map.new(nodes, &{&1, 0.0})

      raw =
        Enum.reduce(sources, initial, fn source, acc ->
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

  # Brandes' algorithm: unweighted BFS from `source` tracking shortest-path
  # distances `dist` and path counts `sigma`, then accumulating dependencies
  # `delta` back up the shortest-path DAG.
  defp accumulate(adjacency, source, acc) do
    {order, preds, sigma} = bfs(adjacency, source)
    delta = Map.new(order, fn node -> {node, 0.0} end)

    order
    |> Enum.reverse()
    |> Enum.reduce({delta, acc}, fn w, {delta, scores} ->
      delta_w = Map.get(delta, w, 0.0)
      sigma_w = Map.get(sigma, w, 1)

      delta =
        preds
        |> Map.get(w, [])
        |> Enum.reduce(delta, fn v, d ->
          sigma_v = Map.get(sigma, v, 1)
          contrib = sigma_v / sigma_w * (1.0 + delta_w)
          Map.update(d, v, contrib, &(&1 + contrib))
        end)

      # Undirected projection: each unordered pair is counted twice, so half
      # of `delta[w]` is added to `scores[w]`. Leaves have `delta[w] == 0.0`
      # and correctly receive 0 centrality.
      scores =
        if w != source do
          Map.update(scores, w, delta_w / 2.0, &(&1 + delta_w / 2.0))
        else
          scores
        end

      {delta, scores}
    end)
    |> elem(1)
  end

  defp bfs(adjacency, source) do
    do_bfs(adjacency, [source], %{source => 0}, %{source => 1}, %{}, [])
  end

  defp do_bfs(_adjacency, [], _dist, sigma, preds, order) do
    {Enum.reverse(order), preds, sigma}
  end

  defp do_bfs(adjacency, frontier, dist, sigma, preds, order) do
    {next, dist, sigma, preds, order} =
      Enum.reduce(frontier, {[], dist, sigma, preds, order}, fn v, {nxt, d, s, p, ord} ->
        ord = [v | ord]
        dv = Map.fetch!(d, v)
        sv = Map.fetch!(s, v)
        neighbours = adjacency |> Map.get(v, %{}) |> Map.keys() |> Enum.sort()

        Enum.reduce(neighbours, {nxt, d, s, p, ord}, fn w, {n2, d2, s2, p2, o2} ->
          case Map.get(d2, w) do
            nil ->
              {[w | n2], Map.put(d2, w, dv + 1), Map.put(s2, w, sv),
               Map.update(p2, w, [v], &[v | &1]), o2}

            dw when dw == dv + 1 ->
              {n2, d2, Map.update!(s2, w, &(&1 + sv)), Map.update(p2, w, [v], &[v | &1]), o2}

            _ ->
              {n2, d2, s2, p2, o2}
          end
        end)
      end)

    do_bfs(adjacency, Enum.reverse(next), dist, sigma, preds, order)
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
