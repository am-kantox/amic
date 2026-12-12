defmodule AmicStore.SemanticLayerTest do
  @moduledoc """
  Tests for the semantic layer: topic persistence and semantic edges.

  These exercise the Phase 2 integration between `AmicNlp` (topic extraction)
  and `AmicCore.Graph` (the weighted union the ranking walks).
  """
  use AmicStore.DataCase, async: false

  alias AmicCore.Graph
  alias AmicNlp.{Profile, Topic}
  alias AmicStore.{Actor, ActorTopic, Follow, GraphLoader, Post, Repo}

  defp insert_actor(ap_id, attrs \\ %{}) do
    {:ok, actor} =
      Repo.insert(
        Actor.changeset(%Actor{}, Map.merge(%{ap_id: ap_id, host: URI.parse(ap_id).host}, attrs))
      )

    actor
  end

  defp follow(from, to) do
    {:ok, _} =
      Repo.insert(Follow.changeset(%Follow{}, %{follower_id: from.id, followee_id: to.id}))
  end

  defp put_topics(actor, topics) do
    Enum.each(topics, fn {topic, weight} ->
      {:ok, _} =
        Repo.insert(
          ActorTopic.changeset(%ActorTopic{}, %{
            actor_id: actor.id,
            topic: topic,
            weight: weight
          })
        )
    end)
  end

  describe "ActorTopic" do
    test "requires actor_id and topic" do
      changeset = ActorTopic.changeset(%ActorTopic{}, %{})
      refute changeset.valid?
      assert %{topic: ["can't be blank"], actor_id: ["can't be blank"]} = errors_on(changeset)
    end

    test "rejects a negative weight" do
      actor = insert_actor("https://a.example/alice")

      changeset =
        ActorTopic.changeset(%ActorTopic{}, %{
          actor_id: actor.id,
          topic: "rust",
          weight: -1.0
        })

      refute changeset.valid?
    end

    test "rejects a duplicate topic for the same actor" do
      actor = insert_actor("https://a.example/alice")
      attrs = %{actor_id: actor.id, topic: "rust", weight: 0.5}
      {:ok, _} = Repo.insert(ActorTopic.changeset(%ActorTopic{}, attrs))

      assert {:error, changeset} = Repo.insert(ActorTopic.changeset(%ActorTopic{}, attrs))
      assert %{actor_id: ["has already been taken"]} = errors_on(changeset)
    end
  end

  describe "Post" do
    test "hashes content without storing it" do
      hash = Post.hash("hello world")
      assert String.length(hash) == 64
      assert hash =~ ~r/^[0-9a-f]+$/
    end

    test "hashing is deterministic" do
      assert Post.hash("hello") == Post.hash("hello")
    end

    test "different content hashes differently" do
      refute Post.hash("hello") == Post.hash("world")
    end

    test "requires actor_id, ap_id and content_hash" do
      changeset = Post.changeset(%Post{}, %{})
      refute changeset.valid?
      assert %{actor_id: _, ap_id: _, content_hash: _} = errors_on(changeset)
    end

    test "rejects a duplicate ap_id" do
      actor = insert_actor("https://a.example/alice")

      attrs = %{
        actor_id: actor.id,
        ap_id: "https://a.example/posts/1",
        content_hash: Post.hash("x")
      }

      {:ok, _} = Repo.insert(Post.changeset(%Post{}, attrs))
      assert {:error, changeset} = Repo.insert(Post.changeset(%Post{}, attrs))
      assert %{ap_id: ["has already been taken"]} = errors_on(changeset)
    end
  end

  describe "GraphLoader topic projection" do
    test "projects topic vectors onto actors" do
      actor = insert_actor("https://a.example/alice")
      put_topics(actor, %{"rust" => 0.8, "elixir" => 0.6})

      graph = GraphLoader.load()

      assert graph.actors["https://a.example/alice"].topics == %{"rust" => 0.8, "elixir" => 0.6}
    end

    test "actors without topics get an empty vector" do
      insert_actor("https://a.example/alice")

      graph = GraphLoader.load()
      assert graph.actors["https://a.example/alice"].topics == %{}
    end

    test "include_topics: false skips topic loading" do
      actor = insert_actor("https://a.example/alice")
      put_topics(actor, %{"rust" => 1.0})

      graph = GraphLoader.load(include_topics: false)
      assert graph.actors["https://a.example/alice"].topics == %{}
    end
  end

  describe "semantic edges" do
    test "actors sharing a topic gain a semantic edge" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")

      put_topics(alice, Topic.extract("rust cargo crates"))
      put_topics(bob, Topic.extract("rust cargo crates"))

      graph = GraphLoader.load()

      edge = graph.edges[{"https://a.example/alice", "https://b.example/bob"}]
      assert edge != nil
      assert Map.has_key?(edge.layers, :semantic)
    end

    test "semantic edges are bidirectional" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")
      put_topics(alice, Topic.extract("rust cargo"))
      put_topics(bob, Topic.extract("rust cargo"))

      graph = GraphLoader.load()

      assert Graph.out_neighbours(graph, "https://a.example/alice") == ["https://b.example/bob"]
      assert Graph.out_neighbours(graph, "https://b.example/bob") == ["https://a.example/alice"]
    end

    test "dissimilar actors gain no semantic edge" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")

      put_topics(alice, %{"rust" => 1.0})
      put_topics(bob, %{"music" => 1.0})

      graph = GraphLoader.load()
      assert graph.edges == %{}
    end

    test "semantic_edge_min controls the threshold" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")

      put_topics(alice, Topic.extract("rust cargo music"))
      put_topics(bob, Topic.extract("rust cargo cooking"))

      permissive = GraphLoader.load(semantic_edge_min: 0.0)
      assert map_size(permissive.edges) > 0

      strict = GraphLoader.load(semantic_edge_min: 1.1)
      assert strict.edges == %{}
    end

    test "a follow and a shared topic combine into one weighted edge" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")
      follow(alice, bob)
      put_topics(alice, Topic.extract("rust cargo"))
      put_topics(bob, Topic.extract("rust cargo"))

      graph = GraphLoader.load()
      edge = graph.edges[{"https://a.example/alice", "https://b.example/bob"}]

      assert Map.has_key?(edge.layers, :social)
      assert Map.has_key?(edge.layers, :semantic)
      assert edge.weight > 1.0
    end
  end

  describe "load_neighbourhood with topics" do
    test "projects topics into the neighbourhood graph" do
      alice = insert_actor("https://a.example/alice")
      bob = insert_actor("https://b.example/bob")
      follow(alice, bob)
      put_topics(alice, %{"rust" => 1.0})

      {:ok, graph} = GraphLoader.load_neighbourhood("https://a.example/alice", 1)
      assert graph.actors["https://a.example/alice"].topics == %{"rust" => 1.0}
    end
  end

  describe "end to end: text to ranked suggestions" do
    test "topic similarity surfaces an actor with no social path" do
      alice = insert_actor("https://a.example/alice")
      dave = insert_actor("https://d.example/dave")

      # No follow between them at all — only shared subject matter.
      alice_profile =
        Profile.build([
          %{text: "Writing rust and cargo all day, the borrow checker is kind"},
          %{text: "More rust, more crates, building with cargo"}
        ])

      dave_profile =
        Profile.build([
          %{text: "Rust cargo crates are my whole weekend"},
          %{text: "Building with rust and cargo again"}
        ])

      put_topics(alice, alice_profile.topics)
      put_topics(dave, dave_profile.topics)

      {:ok, graph} = GraphLoader.load_neighbourhood("https://a.example/alice", 2)

      assert {:ok, results} = AmicCore.Rank.Walk.rank(graph, "https://a.example/alice")

      assert Enum.any?(results, fn {actor, _} -> actor == "https://d.example/dave" end)
    end
  end
end
