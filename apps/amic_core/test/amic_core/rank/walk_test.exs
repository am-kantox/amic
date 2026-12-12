defmodule AmicCore.Rank.WalkTest do
  use ExUnit.Case, async: true

  alias AmicCore.Graph
  alias AmicCore.Rank.Walk

  defp chain do
    # a -> b -> c -> d
    Graph.new()
    |> Graph.put_actor(id: "a")
    |> Graph.put_actor(id: "b")
    |> Graph.put_actor(id: "c")
    |> Graph.put_actor(id: "d")
    |> Graph.add_edge("a", "b", :social)
    |> Graph.add_edge("b", "c", :social)
    |> Graph.add_edge("c", "d", :social)
  end

  describe "rank/3 error handling" do
    test "unknown seed returns an error tuple" do
      assert {:error, {:unknown_seed, "zzz"}} = Walk.rank(chain(), "zzz")
    end

    test "restart of zero is rejected" do
      assert {:error, {:invalid_restart, r}} = Walk.rank(chain(), "a", restart: 0.0)
      assert r == 0.0
    end

    test "restart of 1 is rejected" do
      assert {:error, {:invalid_restart, 1.0}} = Walk.rank(chain(), "a", restart: 1.0)
    end
  end

  describe "rank/3 behaviour" do
    test "never returns the seed itself" do
      {:ok, results} = Walk.rank(chain(), "a")
      refute Enum.any?(results, fn {actor, _} -> actor == "a" end)
    end

    test "respects the exclude option" do
      {:ok, results} = Walk.rank(chain(), "a", exclude: ["b"])
      refute Enum.any?(results, fn {actor, _} -> actor == "b" end)
    end

    test "scores are descending" do
      {:ok, results} = Walk.rank(chain(), "a")
      scores = Enum.map(results, fn {_, s} -> s end)
      assert scores == Enum.sort(scores, :desc)
    end

    test "closer actors score higher than distant ones" do
      {:ok, results} = Walk.rank(chain(), "a")
      scores = Map.new(results)
      assert scores["b"] > scores["c"]
      assert scores["c"] > scores["d"]
    end

    test "respects the limit option" do
      {:ok, results} = Walk.rank(chain(), "a", limit: 1)
      assert length(results) == 1
    end

    test "is deterministic across repeated runs" do
      graph = AmicCore.Synthetic.build(actors: 30, seed: 7)
      assert Walk.rank(graph, "actor1") == Walk.rank(graph, "actor1")
    end

    test "excludes opted-out actors" do
      graph =
        chain()
        |> Graph.put_actor(id: "b", opted_out: true)

      {:ok, results} = Walk.rank(graph, "a")
      refute Enum.any?(results, fn {actor, _} -> actor == "b" end)
    end

    test "excludes non-discoverable actors" do
      graph =
        chain()
        |> Graph.put_actor(id: "b", discoverable: false)

      {:ok, results} = Walk.rank(graph, "a")
      refute Enum.any?(results, fn {actor, _} -> actor == "b" end)
    end

    test "language filter keeps only matching actors" do
      graph =
        Graph.new()
        |> Graph.put_actor(id: "a", langs: ["ca"])
        |> Graph.put_actor(id: "b", langs: ["ca"])
        |> Graph.put_actor(id: "c", langs: ["en"])
        |> Graph.add_edge("a", "b", :social)
        |> Graph.add_edge("a", "c", :social)

      {:ok, results} = Walk.rank(graph, "a", langs: ["ca"])
      assert Enum.map(results, fn {actor, _} -> actor end) == ["b"]
    end

    test "empty language filter keeps everyone" do
      graph =
        Graph.new()
        |> Graph.put_actor(id: "a", langs: ["ca"])
        |> Graph.put_actor(id: "b", langs: ["en"])
        |> Graph.add_edge("a", "b", :social)

      {:ok, results} = Walk.rank(graph, "a", langs: [])
      assert length(results) == 1
    end

    test "handles a graph with no edges" do
      graph =
        Graph.new()
        |> Graph.put_actor(id: "a")
        |> Graph.put_actor(id: "b")

      assert {:ok, []} = Walk.rank(graph, "a")
    end

    test "handles dangling nodes without crashing" do
      graph =
        Graph.new()
        |> Graph.put_actor(id: "a")
        |> Graph.put_actor(id: "b")
        |> Graph.put_actor(id: "c")
        |> Graph.add_edge("a", "b", :social)
        |> Graph.add_edge("b", "c", :social)

      assert {:ok, results} = Walk.rank(graph, "a")
      assert length(results) == 2
    end
  end
end
