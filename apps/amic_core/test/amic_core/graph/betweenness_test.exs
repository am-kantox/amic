defmodule AmicCore.Graph.BetweennessTest do
  use ExUnit.Case, async: true

  alias AmicCore.Graph
  alias AmicCore.Graph.Betweenness

  # Two triangles joined only through "bridge".
  defp two_clusters do
    Graph.new()
    |> then(fn g ->
      Enum.reduce(~W(a1 a2 a3 b1 b2 b3 bridge), g, &Graph.put_actor(&2, id: &1))
    end)
    |> Graph.add_edge("a1", "a2", :social)
    |> Graph.add_edge("a2", "a3", :social)
    |> Graph.add_edge("a3", "a1", :social)
    |> Graph.add_edge("b1", "b2", :social)
    |> Graph.add_edge("b2", "b3", :social)
    |> Graph.add_edge("b3", "b1", :social)
    |> Graph.add_edge("a1", "bridge", :social)
    |> Graph.add_edge("bridge", "b1", :social)
  end

  describe "scores/2" do
    test "the only connector between clusters scores highest" do
      scores = Betweenness.scores(two_clusters())
      assert scores["bridge"] == 1.0
    end

    test "interior nodes score lower than connector-adjacent ones" do
      scores = Betweenness.scores(two_clusters())

      assert scores["a1"] > scores["a2"]
      assert scores["b1"] > scores["b2"]
    end

    test "scores are normalised to 0.0..1.0" do
      Enum.each(Betweenness.scores(two_clusters()), fn {_actor, score} ->
        assert score >= 0.0
        assert score <= 1.0
      end)
    end

    test "an empty graph yields no scores" do
      assert Betweenness.scores(Graph.new()) == %{}
    end

    test "a single isolated actor yields no scores" do
      graph = Graph.put_actor(Graph.new(), id: "a")
      assert Betweenness.scores(graph) == %{}
    end

    test "a path graph puts the midpoint highest" do
      graph =
        Graph.new()
        |> then(fn g -> Enum.reduce(~W(a b c d e), g, &Graph.put_actor(&2, id: &1)) end)
        |> Graph.add_edge("a", "b", :social)
        |> Graph.add_edge("b", "c", :social)
        |> Graph.add_edge("c", "d", :social)
        |> Graph.add_edge("d", "e", :social)

      scores = Betweenness.scores(graph)
      assert scores["c"] == 1.0
    end

    test "is deterministic" do
      graph = two_clusters()
      assert Betweenness.scores(graph) == Betweenness.scores(graph)
    end

    test "a star graph puts the centre highest" do
      graph =
        Graph.new()
        |> then(fn g -> Enum.reduce(~W(centre l1 l2 l3 l4), g, &Graph.put_actor(&2, id: &1)) end)
        |> Graph.add_edge("centre", "l1", :social)
        |> Graph.add_edge("centre", "l2", :social)
        |> Graph.add_edge("centre", "l3", :social)
        |> Graph.add_edge("centre", "l4", :social)

      scores = Betweenness.scores(graph)
      assert scores["centre"] == 1.0
      # True Brandes: leaves lie on zero shortest paths and must score 0.0.
      assert scores["l1"] == 0.0
      assert scores["l2"] == 0.0
    end
  end

  describe "top/3" do
    test "returns the highest-betweenness nodes" do
      [{actor, score} | _] = Betweenness.top(two_clusters(), 3)
      assert actor == "bridge"
      assert score == 1.0
    end

    test "respects the limit" do
      assert length(Betweenness.top(two_clusters(), 2)) == 2
    end

    test "excludes named actors" do
      results = Betweenness.top(two_clusters(), 10, exclude: ["bridge"])
      refute Enum.any?(results, fn {actor, _} -> actor == "bridge" end)
    end

    test "results are sorted descending" do
      scores = Enum.map(Betweenness.top(two_clusters(), 10), fn {_, s} -> s end)
      assert scores == Enum.sort(scores, :desc)
    end
  end
end
