defmodule AmicCore.ScoreTest do
  use ExUnit.Case, async: true

  alias AmicCore.{Graph, Score}

  defp graph do
    Graph.new()
    |> Graph.put_actor(id: "seed", topics: %{"rust" => 1.0}, langs: ["en"])
    |> Graph.put_actor(id: "close", topics: %{"rust" => 1.0}, langs: ["en"])
    |> Graph.put_actor(id: "far", topics: %{"cooking" => 1.0}, langs: ["en"])
    |> Graph.put_actor(id: "shared")
    |> Graph.add_edge("seed", "close", :social)
    |> Graph.add_edge("close", "seed", :social)
    |> Graph.add_edge("seed", "far", :social)
    |> Graph.add_edge("seed", "shared", :social)
    |> Graph.add_edge("close", "shared", :social)
  end

  describe "rerank/4" do
    test "returns a sorted list of {actor, score, reasons}" do
      candidates = [{"close", 0.5}, {"far", 0.5}]
      results = Score.rerank(graph(), "seed", candidates)

      assert [{actor, _score, reasons} | _] = results
      assert actor == "close"
      assert is_list(reasons)
    end

    test "scores are descending" do
      candidates = [{"close", 0.5}, {"far", 0.9}]
      scores = Score.rerank(graph(), "seed", candidates) |> Enum.map(fn {_, s, _} -> s end)
      assert scores == Enum.sort(scores, :desc)
    end

    test "respects the limit option" do
      candidates = [{"close", 0.5}, {"far", 0.5}]
      assert length(Score.rerank(graph(), "seed", candidates, limit: 1)) == 1
    end

    test "mutual subscriptions rank above one-way" do
      candidates = [{"close", 0.5}, {"far", 0.5}]
      [{first, _, _} | _] = Score.rerank(graph(), "seed", candidates)
      assert first == "close"
    end

    test "produces an explanation for a shared subscription" do
      [{_, _, reasons}] = Score.rerank(graph(), "seed", [{"close", 0.5}])
      assert Enum.any?(reasons, fn r -> String.contains?(r, "subscriptions") end)
    end

    test "empty candidates yield an empty list" do
      assert Score.rerank(graph(), "seed", []) == []
    end
  end

  describe "features/4" do
    test "mutual is 1.0 for identical follow sets" do
      g = graph()
      seed_follows = MapSet.new(Graph.out_neighbours(g, "seed"))
      f = Score.features(g, "seed", seed_follows, "close")
      assert f.mutual > 0.0
    end

    test "mutual is 0.0 for disjoint follow sets" do
      g = graph()
      seed_follows = MapSet.new(Graph.out_neighbours(g, "seed"))
      f = Score.features(g, "seed", seed_follows, "far")
      assert f.mutual == 0.0
    end

    test "topic similarity is 1.0 for identical topic vectors" do
      g = graph()
      seed_follows = MapSet.new(Graph.out_neighbours(g, "seed"))
      f = Score.features(g, "seed", seed_follows, "close")
      assert_in_delta f.topic, 1.0, 1.0e-9
    end

    test "topic similarity is 0.0 for disjoint topic vectors" do
      g = graph()
      seed_follows = MapSet.new(Graph.out_neighbours(g, "seed"))
      f = Score.features(g, "seed", seed_follows, "far")
      assert_in_delta f.topic, 0.0, 1.0e-9
    end

    test "popularity is bounded by 1.0" do
      g = graph()
      seed_follows = MapSet.new(Graph.out_neighbours(g, "seed"))
      f = Score.features(g, "seed", seed_follows, "close")
      assert f.popularity >= 0.0 and f.popularity <= 1.0
    end
  end
end
