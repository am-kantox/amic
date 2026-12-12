defmodule AmicCrawl.Worker.BuildProfileTest do
  @moduledoc """
  Tests for the profile-building Oban worker.
  """
  use AmicStore.DataCase, async: false

  use Oban.Testing, repo: AmicStore.Repo

  alias AmicCrawl.Store.Ecto, as: EctoStore
  alias AmicCrawl.Worker.BuildProfile
  alias AmicStore.{Actor, ActorTopic, Post, Repo}

  import Ecto.Query

  defp insert_actor(ap_id) do
    {:ok, actor} =
      Repo.insert(Actor.changeset(%Actor{}, %{ap_id: ap_id, host: URI.parse(ap_id).host}))

    actor
  end

  defp insert_post(actor, ap_id, topics, langs \\ ["en"]) do
    {:ok, post} =
      Repo.insert(
        Post.changeset(%Post{}, %{
          actor_id: actor.id,
          ap_id: ap_id,
          topics: topics,
          langs: langs,
          content_hash: Post.hash(ap_id)
        })
      )

    post
  end

  describe "new_job/2" do
    test "builds a changeset with the ap_id argument" do
      changeset = BuildProfile.new_job("https://a.example/alice")
      assert changeset.valid?
      assert changeset.changes.args == %{"ap_id" => "https://a.example/alice"}
    end
  end

  describe "perform/1" do
    test "cancels when the actor is unknown" do
      job = %Oban.Job{args: %{"ap_id" => "https://nope.example/x"}}
      assert {:cancel, :actor_not_found} = BuildProfile.perform(job)
    end

    test "writes topic rows from stored posts" do
      actor = insert_actor("https://a.example/alice")
      insert_post(actor, "https://a.example/posts/1", ["rust", "cargo"])
      insert_post(actor, "https://a.example/posts/2", ["rust"])

      job = %Oban.Job{args: %{"ap_id" => "https://a.example/alice"}}
      assert :ok = BuildProfile.perform(job)

      topics =
        Repo.all(from(t in ActorTopic, where: t.actor_id == ^actor.id, select: t.topic))

      assert "rust" in topics
    end

    test "replaces existing topics rather than merging" do
      actor = insert_actor("https://a.example/alice")

      {:ok, _} =
        Repo.insert(
          ActorTopic.changeset(%ActorTopic{}, %{actor_id: actor.id, topic: "stale", weight: 1.0})
        )

      insert_post(actor, "https://a.example/posts/1", ["rust"])

      job = %Oban.Job{args: %{"ap_id" => "https://a.example/alice"}}
      :ok = BuildProfile.perform(job)

      topics =
        Repo.all(from(t in ActorTopic, where: t.actor_id == ^actor.id, select: t.topic))

      assert "rust" in topics
      refute "stale" in topics
    end

    test "succeeds with no posts, clearing topics" do
      actor = insert_actor("https://a.example/alice")

      {:ok, _} =
        Repo.insert(
          ActorTopic.changeset(%ActorTopic{}, %{actor_id: actor.id, topic: "old", weight: 1.0})
        )

      job = %Oban.Job{args: %{"ap_id" => "https://a.example/alice"}}
      assert :ok = BuildProfile.perform(job)

      assert Repo.all(from(t in ActorTopic, where: t.actor_id == ^actor.id)) == []
    end
  end

  describe "EctoStore.upsert_topics/2" do
    test "creates topic rows" do
      insert_actor("https://a.example/alice")

      assert :ok = EctoStore.upsert_topics("https://a.example/alice", %{"rust" => 0.8})

      actor = Repo.get_by(Actor, ap_id: "https://a.example/alice")
      rows = Repo.all(from(t in ActorTopic, where: t.actor_id == ^actor.id))
      assert length(rows) == 1
      assert hd(rows).topic == "rust"
      assert_in_delta hd(rows).weight, 0.8, 1.0e-9
    end

    test "replaces the whole vector" do
      insert_actor("https://a.example/alice")
      :ok = EctoStore.upsert_topics("https://a.example/alice", %{"rust" => 1.0})
      :ok = EctoStore.upsert_topics("https://a.example/alice", %{"music" => 1.0})

      actor = Repo.get_by(Actor, ap_id: "https://a.example/alice")
      topics = Repo.all(from(t in ActorTopic, where: t.actor_id == ^actor.id, select: t.topic))
      assert topics == ["music"]
    end

    test "creates a stub actor if needed" do
      assert :ok = EctoStore.upsert_topics("https://new.example/x", %{"rust" => 1.0})
      assert Repo.get_by(Actor, ap_id: "https://new.example/x")
    end
  end

  describe "EctoStore.upsert_post/2" do
    test "stores derived features and a hash, not the body" do
      insert_actor("https://a.example/alice")

      :ok =
        EctoStore.upsert_post("https://a.example/alice", %{
          ap_id: "https://a.example/posts/1",
          text: "secret post body",
          topics: ["rust"],
          langs: ["en"]
        })

      post = Repo.get_by(Post, ap_id: "https://a.example/posts/1")
      assert post.topics == ["rust"]
      assert post.langs == ["en"]
      assert post.content_hash == Post.hash("secret post body")
      # The body itself is nowhere in the row.
      refute inspect(post) =~ "secret post body"
    end

    test "is idempotent" do
      insert_actor("https://a.example/alice")

      post = %{ap_id: "https://a.example/posts/1", text: "x", topics: ["rust"], langs: ["en"]}

      :ok = EctoStore.upsert_post("https://a.example/alice", post)
      :ok = EctoStore.upsert_post("https://a.example/alice", post)

      assert Repo.aggregate(Post, :count) == 1
    end
  end
end
