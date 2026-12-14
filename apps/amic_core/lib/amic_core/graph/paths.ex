defmodule AmicCore.Graph.Paths do
  @moduledoc """
  Shortest high-weight paths between two actors.

  Answers "how are these two people connected?" — useful for debugging a
  suggestion ("why is Bob in my list?") and for understanding the shape of a
  neighbourhood.

  ## Weighted shortest path

  A plain BFS finds the path with the fewest hops, which is often not the most
  meaningful one: a two-hop path through a weak semantic edge is less
  interesting than a three-hop path of strong follows.

  This uses Dijkstra over *inverted* weights, so a strong edge (weight 1.0) costs
  little and a weak one (weight 0.1) costs a lot. The result is the path that best
  explains the connection rather than merely the shortest one.

  ## Direction

  Edges are treated as undirected by default: "how are these connected" is a
  structural question, and a path that runs against the arrows is still a real
  connection. Pass `directed: true` to respect direction.
  """

  alias AmicCore.Graph

  @default_max_depth 6

  @type hop :: %{from: String.t(), to: String.t(), weight: float(), layers: map()}
  @type path :: %{hops: [hop()], length: non_neg_integer(), cost: float()}

  @doc """
  Find the cheapest path from `from` to `to`.

  Returns `{:ok, path}` or `{:error, :no_path}`.

  ## Options

    * `:directed` — follow edges in their stated direction (default `false`)
    * `:max_depth` — hop limit (default `#{@default_max_depth}`)
  """
  @spec find(Graph.t(), String.t(), String.t(), keyword()) ::
          {:ok, path()} | {:error, :no_path | :unknown_actor}
  def find(%Graph{} = graph, from, to, opts \\ []) do
    cond do
      not Map.has_key?(graph.actors, from) -> {:error, :unknown_actor}
      not Map.has_key?(graph.actors, to) -> {:error, :unknown_actor}
      from == to -> {:ok, %{hops: [], length: 0, cost: 0.0}}
      true -> search(graph, from, to, opts)
    end
  end

  # Dijkstra over `{node, depth}` states so a cheaper path at `max_depth` never
  # blocks a slightly more expensive path with remaining hop budget.
  defp search(graph, from, to, opts) do
    max_depth = Keyword.get(opts, :max_depth, @default_max_depth)
    directed = Keyword.get(opts, :directed, false)

    initial = %{{from, 0} => {0.0, nil}}

    do_search(graph, to, directed, max_depth, [{0.0, 0, from}], initial)
  end

  defp do_search(_graph, _to, _directed, _max_depth, [], _best), do: {:error, :no_path}

  defp do_search(graph, to, directed, max_depth, queue, best) do
    {cost, depth, node} = Enum.min_by(queue, fn {c, d, n} -> {c, d, n} end)
    queue = List.delete(queue, {cost, depth, node})

    case Map.get(best, {node, depth}) do
      {known_cost, _pred} when known_cost < cost ->
        do_search(graph, to, directed, max_depth, queue, best)

      _ ->
        if node == to do
          {:ok, reconstruct(graph, best, {to, depth})}
        else
          expand(graph, to, directed, max_depth, queue, best, node, cost, depth)
        end
    end
  end

  defp expand(graph, to, directed, max_depth, queue, best, node, cost, depth) do
    if depth >= max_depth do
      do_search(graph, to, directed, max_depth, queue, best)
    else
      next_depth = depth + 1

      {queue, best} =
        graph
        |> neighbours(node, directed)
        |> Enum.reduce({queue, best}, fn {neighbour, weight}, {q, b} ->
          step = cost + edge_cost(weight)
          current = Map.get(b, {neighbour, next_depth})

          if is_nil(current) or step < elem(current, 0) do
            {[{step, next_depth, neighbour} | q],
             Map.put(b, {neighbour, next_depth}, {step, {node, depth}})}
          else
            {q, b}
          end
        end)

      do_search(graph, to, directed, max_depth, queue, best)
    end
  end

  # Invert the weight so strong edges are cheap. A zero weight would make the
  # cost infinite, so it is floored.
  defp edge_cost(weight) when weight > 0.0, do: 1.0 / weight
  defp edge_cost(_weight), do: 1.0e9

  defp neighbours(graph, node, directed) do
    forward = Enum.map(Graph.out_edges(graph, node), fn {to, w} -> {to, w} end)

    if directed do
      forward
    else
      backward =
        Enum.map(Graph.in_neighbours(graph, node), fn from ->
          {from, edge_weight(graph, from, node)}
        end)

      (forward ++ backward)
      |> Enum.reduce(%{}, fn {id, w}, acc ->
        Map.update(acc, id, w, &max(&1, w))
      end)
      |> Map.to_list()
    end
  end

  defp edge_weight(graph, from, to) do
    case Map.get(graph.edges, {from, to}) do
      nil -> 1.0
      edge -> edge.weight
    end
  end

  defp reconstruct(graph, best, state) do
    hops = walk_back(graph, best, state, [])

    %{
      hops: hops,
      length: length(hops),
      cost: best |> Map.fetch!(state) |> elem(0)
    }
  end

  defp walk_back(_graph, _best, nil, acc), do: acc

  defp walk_back(graph, best, {node, _depth} = state, acc) do
    case Map.get(best, state) do
      nil ->
        acc

      {_cost, nil} ->
        acc

      {_cost, {pred, _pred_depth} = pred_state} ->
        walk_back(graph, best, pred_state, [hop(graph, pred, node) | acc])
    end
  end

  # Report the edge as it actually exists, in whichever direction it was found.
  defp hop(graph, from, to) do
    case Map.get(graph.edges, {from, to}) do
      nil ->
        case Map.get(graph.edges, {to, from}) do
          nil -> %{from: from, to: to, weight: 1.0, layers: %{}}
          edge -> %{from: from, to: to, weight: edge.weight, layers: edge.layers}
        end

      edge ->
        %{from: from, to: to, weight: edge.weight, layers: edge.layers}
    end
  end

  @doc """
  Render a path as a readable string, e.g. `a -> b -> c`.
  """
  @spec format(path()) :: String.t()
  def format(%{hops: []}), do: "(same actor)"

  def format(%{hops: [first | _] = hops}) do
    [first.from | Enum.map(hops, & &1.to)]
    |> Enum.join(" -> ")
  end
end
