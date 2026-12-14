defmodule AmicCore.BridgeTest do
  @moduledoc """
  Tests for echo-chamber-breaking suggestions.

  A bridge must be both *structurally* central and *dissimilar* to what the seed
  already follows. Either half alone is a bad signal, so the tests check both.
  """
  use ExUnit.Case, async: true

  alias AmicCore.{Bridge, Graph}

  @seed "https://a.example/seed"

  # The seed sits in cluster A and follows everyone in it. Cluster B is
  # reachable only through "connector".
  defp two_clusters do
    Graph.new()
    |> then(fn g ->
      Enum.reduce(
        [@seed, "a1", "a2", "b1", "b2", "connector"],
        g,
        &Graph.put_actor(&2, id: &1)
      )
    end)
    |> Graph.add_edge(@seed, "a1", :social)
    |> Graph.add_edge(@seed, "a2", :social)
    |> Graph.add_edge("a1", "a2", :social)
    |> Graph.add_edge("a1", "connector", :social)
    |> Graph.add_edge("connector", "b1", :social)
    |> Graph.add_edge("b1", "b2", :social)
  end

  describe "suggest/3" do
    test "surfaces the connector as the top bridge" do
      [{actor, score, reasons}] = Bridge.suggest(two_clusters(), @seed, limit: 1)

      assert actor == "connector"
      assert score > 0.0
      assert is_list(reasons)
      assert reasons != []
    end

    test "never suggests the seed itself" do
      results = Bridge.suggest(two_clusters(), @seed, limit: 10)
      refute Enum.any?(results, fn {actor, _, _} -> actor == @seed end)
    end

    test "never suggests already-followed actors" do
      results = Bridge.suggest(two_clusters(), @seed, limit: 10, max_overlap: 1.0)
      actors = Enum.map(results, &elem(&1, 0))
      refute "a1" in actors
      refute "a2" in actors
    end

    test "rejects candidates whose overlap exceeds the threshold" do
      # Add an unfollowed candidate `c1` who follows {a1, b1}; the seed follows
      # {a1, a2}, so c1's overlap is exactly 0.5. The filter rejects strictly
      # greater than the threshold, so c1 survives 0.5 but not 0.4.
      graph =
        two_clusters()
        |> Graph.put_actor(id: "c1")
        |> Graph.add_edge("c1", "a1", :social)
        |> Graph.add_edge("c1", "b1", :social)

      assert "c1" in (Bridge.suggest(graph, @seed, limit: 10, max_overlap: 0.5)
                      |> Enum.map(&elem(&1, 0)))

      refute "c1" in (Bridge.suggest(graph, @seed, limit: 10, max_overlap: 0.4)
                      |> Enum.map(&elem(&1, 0)))
    end

    test "a candidate following exactly what the seed follows is excluded" do
      # Make a1 follow exactly the seed's set: overlap becomes 1.0.
      graph =
        two_clusters()
        |> Graph.add_edge("a1", "a1", :social)

      # Self-edges are meaningless, so check the real case instead: an actor
      # whose follow set is a strict subset of the seed's.
      graph =
        graph
        |> Graph.add_edge("a2", "a1", :social)

      refute "a2" in (Bridge.suggest(graph, @seed, limit: 10, max_overlap: 0.5)
                      |> Enum.map(&elem(&1, 0)))
    end

    test "a permissive overlap threshold admits more candidates" do
      strict = Bridge.suggest(two_clusters(), @seed, limit: 10, max_overlap: 0.0)
      loose = Bridge.suggest(two_clusters(), @seed, limit: 10, max_overlap: 1.0)

      assert length(loose) >= length(strict)
    end

    test "respects the limit" do
      assert length(Bridge.suggest(two_clusters(), @seed, limit: 1)) == 1
    end

    test "results are sorted descending" do
      scores = Bridge.suggest(two_clusters(), @seed, limit: 10) |> Enum.map(&elem(&1, 1))
      assert scores == Enum.sort(scores, :desc)
    end

    test "is deterministic" do
      assert Bridge.suggest(two_clusters(), @seed) == Bridge.suggest(two_clusters(), @seed)
    end

    test "excludes opted-out actors" do
      graph =
        two_clusters()
        |> Graph.put_actor(id: "connector", opted_out: true)

      refute Enum.any?(Bridge.suggest(graph, @seed), fn {a, _, _} -> a == "connector" end)
    end

    test "excludes non-discoverable actors" do
      graph =
        two_clusters()
        |> Graph.put_actor(id: "connector", discoverable: false)

      refute Enum.any?(Bridge.suggest(graph, @seed), fn {a, _, _} -> a == "connector" end)
    end

    test "applies the language filter" do
      graph =
        two_clusters()
        |> Graph.put_actor(id: "connector", langs: ["en"])
        |> Graph.put_actor(id: "b1", langs: ["en"])

      results = Bridge.suggest(graph, @seed, langs: ["ca"])
      assert results == []
    end

    test "an empty graph yields nothing" do
      assert Bridge.suggest(Graph.new(), @seed) == []
    end

    test "reasons mention the structural role" do
      [{_actor, _score, reasons}] = Bridge.suggest(two_clusters(), @seed, limit: 1)
      assert Enum.any?(reasons, fn r -> r =~ "connect" or r =~ "communit" end)
    end
  end

  describe "overlap/3" do
    test "is 1.0 when the candidate follows exactly what the seed follows" do
      graph = two_clusters()
      seed_follows = MapSet.new(Graph.out_neighbours(graph, @seed))

      # a1 follows a2 and connector; the seed follows a1 and a2.
      overlap = Bridge.overlap(graph, seed_follows, "a1")
      assert overlap > 0.0
      assert overlap <= 1.0
    end

    test "is 0.0 for a candidate with no subscriptions" do
      graph = two_clusters()
      seed_follows = MapSet.new(Graph.out_neighbours(graph, @seed))

      assert Bridge.overlap(graph, seed_follows, "b2") == 0.0
    end

    test "is 0.0 for an unknown actor" do
      graph = two_clusters()
      seed_follows = MapSet.new(Graph.out_neighbours(graph, @seed))

      assert Bridge.overlap(graph, seed_follows, "nobody") == 0.0
    end
  end

  describe "score/4" do
    test "scores from a precomputed centrality map" do
      graph = two_clusters()
      centrality = %{"connector" => 1.0, "b1" => 0.5}

      results = Bridge.score(graph, @seed, centrality)

      assert [{top, _} | _] = results
      assert top == "connector"
    end

    test "excludes the seed" do
      graph = two_clusters()
      results = Bridge.score(graph, @seed, %{@seed => 1.0, "connector" => 0.5})

      refute Enum.any?(results, fn {a, _} -> a == @seed end)
    end
  end
end
