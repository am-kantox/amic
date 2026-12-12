defmodule AmicStore.GraphLoaderTest do
  use AmicStore.DataCase, async: false

  alias AmicCore.Graph
  alias AmicStore.{Actor, Follow, GraphLoader}

  defp insert_actor(ap_id, attrs \\ %{}) do
    {:ok, actor} =
      Repo.insert(
        Actor.changeset(
          %Actor{},
          Map.merge(%{ap_id: ap_id, host: host_of(ap_id)}, attrs)
        )
      )

    actor
  end

  defp host_of(ap_id), do: URI.parse(ap_id).host

  defp follow(from, to, attrs \\ %{}) do
    {:ok, f} =
      Repo.insert(
        Follow.changeset(%Follow{}, Map.merge(%{follower_id: from.id, followee_id: to.id}, attrs))
      )

    f
  end

  describe "load/0" do
    test "returns an empty graph when the store is empty" do
      graph = GraphLoader.load()
      assert Graph.size(graph) == 0
      assert Graph.edge_count(graph) == 0
    end

    test "projects actors into the pure graph" do
      insert_actor("https://a.example/alice", %{langs: ["ca"], discoverable: true})

      graph = GraphLoader.load()
      assert Graph.size(graph) == 1

      actor = graph.actors["https://a.example/alice"]
      assert actor.host == "a.example"
      assert actor.langs == ["ca"]
      assert actor.discoverable == true
    end

    test "projects follows as social edges" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")
      follow(alice, bob)

      graph = GraphLoader.load()
      assert Graph.edge_count(graph) == 1

      assert graph.edges[{"https://a.example/alice", "https://b.example/bob"}].layers.social ==
               1.0
    end

    test "keeps edges directed" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")
      follow(alice, bob)

      graph = GraphLoader.load()
      refute Graph.mutual?(graph, "https://a.example/alice", "https://b.example/bob")
      assert Graph.out_neighbours(graph, "https://a.example/alice") == ["https://b.example/bob"]
      assert Graph.out_neighbours(graph, "https://b.example/bob") == []
    end

    test "loads opted-out actors flagged rather than dropping them" do
      insert_actor("https://a.example/alice", %{opted_out: true})

      graph = GraphLoader.load()
      # Present in the graph, but excluded from suggestions.
      assert Graph.size(graph) == 1
      refute Graph.suggestable?(graph, "https://a.example/alice")
    end

    test "loads non-discoverable actors flagged" do
      insert_actor("https://a.example/alice", %{discoverable: false})

      graph = GraphLoader.load()
      refute Graph.suggestable?(graph, "https://a.example/alice")
    end

    test "loads inactive actors flagged" do
      insert_actor("https://a.example/alice", %{active: false})

      graph = GraphLoader.load()
      refute Graph.suggestable?(graph, "https://a.example/alice")
    end
  end

  describe "load_neighbourhood/2" do
    test "returns not_found for an unknown actor" do
      assert {:error, :not_found} = GraphLoader.load_neighbourhood("https://nope.example/x", 2)
    end

    test "includes the seed" do
      insert_actor("https://a.example/alice")

      {:ok, graph} = GraphLoader.load_neighbourhood("https://a.example/alice", 2)
      assert Graph.size(graph) == 1
      assert Map.has_key?(graph.actors, "https://a.example/alice")
    end

    test "walks one hop to direct follows" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")
      follow(alice, bob)

      {:ok, graph} = GraphLoader.load_neighbourhood("https://a.example/alice", 1)
      assert Map.has_key?(graph.actors, "https://b.example/bob")
    end

    test "walks inbound edges too, so co-follows are visible" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")
      # bob follows alice; alice does not follow bob.
      follow(bob, alice)

      {:ok, graph} = GraphLoader.load_neighbourhood("https://a.example/alice", 1)
      assert Map.has_key?(graph.actors, "https://b.example/bob")
    end

    test "respects the depth bound" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")
      carol = insert_actor("https://c.example/carol")
      follow(alice, bob)
      follow(bob, carol)

      {:ok, graph} = GraphLoader.load_neighbourhood("https://a.example/alice", 1)
      assert Map.has_key?(graph.actors, "https://b.example/bob")
      refute Map.has_key?(graph.actors, "https://c.example/carol")
    end

    test "reaches further actors at greater depth" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")
      carol = insert_actor("https://c.example/carol")
      follow(alice, bob)
      follow(bob, carol)

      {:ok, graph} = GraphLoader.load_neighbourhood("https://a.example/alice", 2)
      assert Map.has_key?(graph.actors, "https://c.example/carol")
    end

    test "depth 0 yields only the seed" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")
      follow(alice, bob)

      {:ok, graph} = GraphLoader.load_neighbourhood("https://a.example/alice", 0)
      assert Graph.size(graph) == 1
    end

    test "produces a graph the ranking engine accepts" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")
      carol = insert_actor("https://c.example/carol")
      follow(alice, bob)
      follow(alice, carol)
      follow(carol, bob)

      {:ok, graph} = GraphLoader.load_neighbourhood("https://a.example/alice", 2)

      assert {:ok, results} = AmicCore.Rank.Walk.rank(graph, "https://a.example/alice")
      assert Enum.any?(results, fn {actor, _} -> actor == "https://b.example/bob" end)
    end
  end
end
