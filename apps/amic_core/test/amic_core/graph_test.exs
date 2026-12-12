defmodule AmicCore.GraphTest do
  use ExUnit.Case, async: true

  alias AmicCore.Graph

  describe "put_actor/2" do
    test "adds an actor and reports size" do
      g = Graph.new() |> Graph.put_actor(id: "a")
      assert Graph.size(g) == 1
      assert g.actors["a"].id == "a"
    end

    test "replaces an actor with the same id" do
      g =
        Graph.new()
        |> Graph.put_actor(id: "a", host: "one")
        |> Graph.put_actor(id: "a", host: "two")

      assert Graph.size(g) == 1
      assert g.actors["a"].host == "two"
    end
  end

  describe "add_edge/5" do
    test "accumulates weight for the same layer" do
      g =
        Graph.new()
        |> Graph.add_edge("a", "b", :social, 1.0)
        |> Graph.add_edge("a", "b", :social, 1.0)

      assert g.edges[{"a", "b"}].layers.social == 2.0
      assert Graph.edge_count(g) == 1
    end

    test "combines layers into a single weighted edge" do
      g =
        Graph.new()
        |> Graph.add_edge("a", "b", :social, 1.0)
        |> Graph.add_edge("a", "b", :interaction, 1.0)

      edge = g.edges[{"a", "b"}]
      assert Map.keys(edge.layers) |> Enum.sort() == [:interaction, :social]
      assert edge.weight == 1.0 * 1.0 + 1.0 * 0.8
    end

    test "edges are directed" do
      g = Graph.new() |> Graph.add_edge("a", "b", :social)
      assert Graph.out_neighbours(g, "a") == ["b"]
      assert Graph.out_neighbours(g, "b") == []
      assert Graph.in_neighbours(g, "b") == ["a"]
    end
  end

  describe "reweight/1" do
    test "recomputes weights from layer weights" do
      g =
        Graph.new()
        |> Graph.add_edge("a", "b", :social, 1.0)
        |> Graph.add_edge("a", "b", :semantic, 1.0)

      before = g.edges[{"a", "b"}].weight
      g = %{g | layer_weights: %{social: 2.0, semantic: 0.0, interaction: 1.0}}
      g = Graph.reweight(g)

      assert g.edges[{"a", "b"}].weight == 2.0
      assert before == 1.6
    end
  end

  describe "mutual?/3" do
    test "true only when both directions exist" do
      g =
        Graph.new()
        |> Graph.add_edge("a", "b", :social)
        |> Graph.add_edge("b", "a", :social)

      assert Graph.mutual?(g, "a", "b")
      assert Graph.mutual?(g, "b", "a")

      one_way = Graph.new() |> Graph.add_edge("a", "b", :social)
      refute Graph.mutual?(one_way, "a", "b")
    end
  end

  describe "suggestable?/2" do
    test "false for unknown actors" do
      refute Graph.suggestable?(Graph.new(), "nobody")
    end

    test "false for opted-out actors" do
      g = Graph.new() |> Graph.put_actor(id: "a", opted_out: true)
      refute Graph.suggestable?(g, "a")
    end

    test "false for non-discoverable actors" do
      g = Graph.new() |> Graph.put_actor(id: "a", discoverable: false)
      refute Graph.suggestable?(g, "a")
    end

    test "false for inactive actors" do
      g = Graph.new() |> Graph.put_actor(id: "a", active?: false)
      refute Graph.suggestable?(g, "a")
    end

    test "true for a normal actor" do
      g = Graph.new() |> Graph.put_actor(id: "a")
      assert Graph.suggestable?(g, "a")
    end
  end
end
