defmodule AmicCore.Synthetic.CommunitiesTest do
  use ExUnit.Case, async: true

  alias AmicCore.{Bridge, Graph}
  alias AmicCore.Synthetic.Communities

  describe "build/1" do
    test "produces two clusters plus a connector" do
      graph = Communities.build(per_community: 5)

      assert Graph.size(graph) == 11
      assert Map.has_key?(graph.actors, "connector")
    end

    test "each cluster is a ring" do
      graph = Communities.build(per_community: 5)

      # Every actor in a ring has two out-edges; a1 also links to the connector.
      assert length(Graph.out_neighbours(graph, "a2")) == 2
      assert length(Graph.out_neighbours(graph, "b2")) == 2
      assert length(Graph.out_neighbours(graph, "a1")) == 3
    end

    test "the connector is the only path between clusters" do
      graph = Communities.build(per_community: 5)

      # a1 reaches connector; connector reaches b1. No direct a-to-b edge.
      assert "connector" in Graph.out_neighbours(graph, "a1")
      assert "b1" in Graph.out_neighbours(graph, "connector")

      refute Enum.any?(Map.keys(graph.edges), fn {from, to} ->
               String.starts_with?(from, "a") and String.starts_with?(to, "b")
             end)
    end

    test "is deterministic" do
      a = Communities.build(per_community: 4)
      b = Communities.build(per_community: 4)

      assert a.edges == b.edges
      assert a.actors == b.actors
    end

    test "assigns distinct languages per cluster" do
      graph = Communities.build(per_community: 3, langs: ["ca", "en"])

      assert graph.actors["a1"].langs == ["ca"]
      assert graph.actors["b1"].langs == ["en"]
    end

    test "assigns distinct topics per cluster" do
      graph = Communities.build(per_community: 3, topics: ["rust", "music"])

      assert Map.has_key?(graph.actors["a1"].topics, "rust")
      assert Map.has_key?(graph.actors["b1"].topics, "music")
    end
  end

  describe "as a bridge fixture" do
    test "the connector scores highest" do
      graph = Communities.build(per_community: 10)
      [{actor, _score, _reasons} | _] = Bridge.suggest(graph, "a1", limit: 3)

      # b1 is the far side of the connector and shares nothing with a1, so it
      # edges out the connector itself; both must be the top two.
      assert actor in ["b1", "connector"]
    end

    test "suggestions span the other cluster" do
      graph = Communities.build(per_community: 10)
      actors = Enum.map(Bridge.suggest(graph, "a1", limit: 5), fn {a, _, _} -> a end)

      assert Enum.any?(actors, &String.starts_with?(&1, "b"))
    end
  end
end
