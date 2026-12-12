defmodule AmicCore.SyntheticTest do
  use ExUnit.Case, async: true

  alias AmicCore.{Graph, Synthetic}

  describe "build/1" do
    test "produces the requested number of actors" do
      graph = Synthetic.build(actors: 12, seed: 1)
      assert Graph.size(graph) == 12
    end

    test "is reproducible for the same seed" do
      a = Synthetic.build(actors: 20, seed: 99)
      b = Synthetic.build(actors: 20, seed: 99)
      assert a.edges == b.edges
      assert a.actors == b.actors
    end

    test "differs for different seeds" do
      a = Synthetic.build(actors: 20, seed: 1)
      b = Synthetic.build(actors: 20, seed: 2)
      refute a.edges == b.edges
    end

    test "never creates self-edges" do
      graph = Synthetic.build(actors: 15, seed: 3)
      refute Enum.any?(Map.keys(graph.edges), fn {from, to} -> from == to end)
    end

    test "creates edges in more than one layer" do
      graph = Synthetic.build(actors: 25, seed: 4)

      layers =
        graph.edges
        |> Enum.flat_map(fn {_k, e} -> Map.keys(e.layers) end)
        |> Enum.uniq()
        |> Enum.sort()

      assert :social in layers
      assert :semantic in layers
    end
  end

  describe "to_map/1 and from_map/1" do
    test "round-trips a graph" do
      original = Synthetic.build(actors: 15, seed: 5)
      restored = original |> Synthetic.to_map() |> Synthetic.from_map()

      assert Graph.size(restored) == Graph.size(original)
      assert Graph.edge_count(restored) == Graph.edge_count(original)
      assert restored.layer_weights == original.layer_weights
    end

    test "round-trips actor attributes" do
      original = Synthetic.build(actors: 10, seed: 6)
      restored = original |> Synthetic.to_map() |> Synthetic.from_map()

      Enum.each(original.actors, fn {id, actor} ->
        assert restored.actors[id].langs == actor.langs
        assert restored.actors[id].host == actor.host
      end)
    end

    test "round-trips edge layer weights" do
      original = Synthetic.build(actors: 10, seed: 8)
      restored = original |> Synthetic.to_map() |> Synthetic.from_map()

      Enum.each(original.edges, fn {key, edge} ->
        assert restored.edges[key].layers == edge.layers
      end)
    end
  end
end
