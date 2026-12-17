defmodule AmicCrawl.Worker.ProfileActorTest do
  use AmicStore.DataCase, async: false

  alias AmicCrawl.Worker.ProfileActor
  alias AmicStore.{Actor, ActorTopic, OptOut, Repo}

  defmodule FakeClient do
    def fetch_actor("https://a.example/users/alice", _opts) do
      {:ok,
       %{
         id: "https://a.example/users/alice",
         preferred_username: "alice",
         name: "Alice",
         outbox: "https://a.example/users/alice/outbox",
         discoverable: true,
         indexable: true,
         opted_out: false,
         langs: []
       }}
    end

    def fetch_actor("https://a.example/users/private", _opts) do
      {:ok,
       %{
         id: "https://a.example/users/private",
         preferred_username: "private",
         name: "Private",
         outbox: "https://a.example/users/private/outbox",
         discoverable: false,
         indexable: true,
         opted_out: false,
         langs: []
       }}
    end

    def fetch_outbox("https://a.example/users/alice/outbox", _opts) do
      {:ok,
       [
         %{
           ap_id: "https://a.example/users/alice/statuses/1",
           text: "<p>Building Elixir OTP and #kubernetes services today</p>",
           published_at: ~U[2026-12-17 12:00:00Z]
         },
         %{
           ap_id: "https://a.example/users/alice/statuses/2",
           text: "<p>More #kubernetes and Elixir BEAM performance notes</p>",
           published_at: ~U[2026-12-17 13:00:00Z]
         }
       ]}
    end
  end

  describe "unprofiled_actor_ids/1" do
    test "returns only active discoverable non-opted-out actors without actor_topics" do
      {:ok, unprofiled} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://a.example/users/unprofiled",
            host: "a.example",
            discoverable: true
          })
        )

      {:ok, profiled} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://a.example/users/profiled",
            host: "a.example",
            discoverable: true
          })
        )

      {:ok, _} =
        Repo.insert(
          ActorTopic.changeset(%ActorTopic{}, %{
            actor_id: profiled.id,
            topic: "elixir",
            weight: 1.0
          })
        )

      {:ok, _private} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://a.example/users/hidden",
            host: "a.example",
            discoverable: false
          })
        )

      {:ok, opted} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://a.example/users/opted",
            host: "a.example",
            discoverable: true
          })
        )

      :ok = OptOut.register(opted.ap_id)

      ids = ProfileActor.unprofiled_actor_ids(20)
      assert ids == [unprofiled.ap_id]
    end
  end

  describe "perform/1" do
    test "fetches outbox, persists posts, and builds actor_topics inline" do
      {:ok, alice} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://a.example/users/alice",
            host: "a.example",
            discoverable: true
          })
        )

      job = %Oban.Job{
        args: %{
          "ap_id" => alice.ap_id,
          "client" => Atom.to_string(FakeClient),
          "robots" => "ignore",
          "budget" => "ignore"
        }
      }

      assert :ok = ProfileActor.perform(job)

      topics =
        Repo.all(ActorTopic)
        |> Enum.filter(&(&1.actor_id == alice.id))
        |> Enum.map(& &1.topic)

      assert "elixir" in topics
      assert "#kubernetes" in topics
    end

    test "skips non-discoverable actors without fetching their outbox" do
      job = %Oban.Job{
        args: %{
          "ap_id" => "https://a.example/users/private",
          "client" => Atom.to_string(FakeClient),
          "robots" => "ignore",
          "budget" => "ignore"
        }
      }

      assert :ok = ProfileActor.perform(job)
      assert Repo.all(ActorTopic) == []
    end
  end
end
