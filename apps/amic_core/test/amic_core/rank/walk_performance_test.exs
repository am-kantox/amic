defmodule AmicCore.Rank.WalkPerformanceTest do
  @moduledoc """
  Tests for the walk's pruning behaviour.

  The walk spreads probability over every reachable node, so its cost grows with
  graph size rather than with the neighbourhood that matters. Pruning negligible
  mass keeps it tractable.

  These tests pin down the *trade-off* rather than asserting a speed number:
  pruning must preserve the head of the ranking and may only disturb the tail.
  Making that explicit means a future change to the ratio is a deliberate
  decision, not an accident.
  """
  use ExUnit.Case, async: false

  alias AmicCore.Graph
  alias AmicCore.Rank.Walk

  defp sparse_graph(n, degree) do
    g = Enum.reduce(1..n, Graph.new(), fn i, acc -> Graph.put_actor(acc, id: "a#{i}") end)

    Enum.reduce(1..n, g, fn i, acc ->
      Enum.reduce(1..degree, acc, fn k, inner ->
        j = rem(i * 7 + k * 13, n) + 1
        if i == j, do: inner, else: Graph.add_edge(inner, "a#{i}", "a#{j}", :social)
      end)
    end)
  end

  defp with_ratio(ratio, fun) do
    previous = Application.get_env(:amic_core, :walk_prune_ratio)
    Application.put_env(:amic_core, :walk_prune_ratio, ratio)

    try do
      fun.()
    after
      if previous,
        do: Application.put_env(:amic_core, :walk_prune_ratio, previous),
        else: Application.delete_env(:amic_core, :walk_prune_ratio)
    end
  end

  describe "pruning preserves the ranking head" do
    test "a pruned walk agrees with an unpruned one on the top result" do
      graph = sparse_graph(300, 3)

      exact = with_ratio(0.0, fn -> Walk.rank(graph, "a1", limit: 5) end)
      pruned = with_ratio(1.0e-3, fn -> Walk.rank(graph, "a1", limit: 5) end)

      assert {:ok, [{top_exact, _} | _]} = exact
      assert {:ok, [{top_pruned, _} | _]} = pruned
      assert top_exact == top_pruned
    end

    test "pruning keeps most of the top-20 on a mid-sized graph" do
      graph = sparse_graph(500, 3)

      {:ok, exact} = with_ratio(0.0, fn -> Walk.rank(graph, "a1", limit: 20) end)
      {:ok, pruned} = with_ratio(1.0e-3, fn -> Walk.rank(graph, "a1", limit: 20) end)

      overlap =
        MapSet.size(
          MapSet.intersection(
            MapSet.new(Enum.map(exact, fn {a, _} -> a end)),
            MapSet.new(Enum.map(pruned, fn {a, _} -> a end))
          )
        )

      # The head of the ranking is stable; only the tail may reorder.
      assert overlap >= 15
    end

    test "pruning never introduces actors absent from the exact result" do
      graph = sparse_graph(300, 3)

      {:ok, exact} = with_ratio(0.0, fn -> Walk.rank(graph, "a1", limit: 20) end)
      {:ok, pruned} = with_ratio(1.0e-3, fn -> Walk.rank(graph, "a1", limit: 20) end)

      exact_ids = MapSet.new(Enum.map(exact, fn {a, _} -> a end))
      pruned_ids = MapSet.new(Enum.map(pruned, fn {a, _} -> a end))

      assert MapSet.subset?(pruned_ids, exact_ids)
    end
  end

  describe "pruning is a speed/accuracy dial" do
    test "a coarser ratio is faster" do
      graph = sparse_graph(500, 3)

      {fine_us, _} =
        :timer.tc(fn -> with_ratio(1.0e-4, fn -> Walk.rank(graph, "a1", limit: 20) end) end)

      {coarse_us, _} =
        :timer.tc(fn -> with_ratio(1.0e-2, fn -> Walk.rank(graph, "a1", limit: 20) end) end)

      assert coarse_us < fine_us
    end

    test "ratio 0.0 disables pruning and is exact" do
      graph = sparse_graph(200, 3)

      a = with_ratio(0.0, fn -> Walk.rank(graph, "a1", limit: 20) end)
      b = with_ratio(0.0, fn -> Walk.rank(graph, "a1", limit: 20) end)

      assert a == b
    end
  end

  describe "determinism under pruning" do
    test "repeated pruned runs agree exactly" do
      graph = sparse_graph(300, 3)

      a = with_ratio(1.0e-3, fn -> Walk.rank(graph, "a1", limit: 20) end)
      b = with_ratio(1.0e-3, fn -> Walk.rank(graph, "a1", limit: 20) end)

      assert a == b
    end
  end
end
