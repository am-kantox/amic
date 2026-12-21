defmodule AmicCrawl.Worker.ProfileActorTest do
  use AmicStore.DataCase, async: false
  use Oban.Testing, repo: AmicStore.Repo

  alias AmicCrawl.Worker.ProfileActor
  alias AmicStore.{Actor, ActorTopic, CrawlBudget, OptOut, Repo}

  setup do
    AmicCrawl.RateLimiter.reset()
    :ok
  end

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

    def fetch_actor("https://a.example/users/empty", _opts) do
      {:ok,
       %{
         id: "https://a.example/users/empty",
         preferred_username: "empty",
         name: "Empty",
         outbox: "https://a.example/users/empty/outbox",
         discoverable: true,
         indexable: true,
         opted_out: false,
         langs: []
       }}
    end

    def fetch_outbox("https://a.example/users/empty/outbox", _opts), do: {:ok, []}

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

    test "orders unprofiled actors strictly breadth-first by crawl_circle, including stubs, and skips recently attempted ones" do
      now = DateTime.truncate(DateTime.utc_now(), :second)

      {:ok, c3} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://d.example/users/c3",
            host: "d.example",
            crawl_circle: 3,
            indexed_at: now
          })
        )

      {:ok, c2_stub} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://c.example/users/c2_stub",
            host: "c.example",
            crawl_circle: 2
          })
        )

      {:ok, c1} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://b.example/users/c1",
            host: "b.example",
            crawl_circle: 1
          })
        )

      {:ok, recently_attempted} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://b.example/users/attempted",
            host: "b.example",
            crawl_circle: 1,
            profile_attempted_at: now
          })
        )

      ids = ProfileActor.unprofiled_actor_ids(20)

      assert ids == [c1.ap_id, c2_stub.ap_id, c3.ap_id]
      refute recently_attempted.ap_id in ids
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
        for row <- Repo.all(ActorTopic), row.actor_id == alice.id, do: row.topic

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

    test "marks profile_attempted_at when outbox is empty so actor does not starve backfill" do
      {:ok, empty} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://a.example/users/empty",
            host: "a.example",
            crawl_circle: 1,
            discoverable: true
          })
        )

      job = %Oban.Job{
        args: %{
          "ap_id" => empty.ap_id,
          "client" => Atom.to_string(FakeClient),
          "robots" => "ignore",
          "budget" => "ignore"
        }
      }

      assert :ok = ProfileActor.perform(job)

      reloaded = Repo.get!(Actor, empty.id)
      assert reloaded.profile_attempted_at != nil
      refute empty.ap_id in ProfileActor.unprofiled_actor_ids(20)
    end

    test "backfill sets priority from crawl_circle, skips exhausted hosts, and respects watermark" do
      {:ok, c1} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://ok1.example/users/c1",
            host: "ok1.example",
            crawl_circle: 1
          })
        )

      {:ok, c2} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://ok2.example/users/c2",
            host: "ok2.example",
            crawl_circle: 2
          })
        )

      exhausted_host = "exhausted-prof-#{System.unique_integer([:positive])}.example"

      {:ok, throttled} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://#{exhausted_host}/users/skip",
            host: exhausted_host,
            crawl_circle: 0
          })
        )

      Application.put_env(:amic_crawl, :host_daily_limits, %{exhausted_host => 1})
      on_exit(fn -> Application.put_env(:amic_crawl, :host_daily_limits, %{}) end)
      assert :ok = CrawlBudget.consume(exhausted_host)

      assert :ok = ProfileActor.perform(%Oban.Job{args: %{"backfill" => true, "limit" => 1}})

      assert_enqueued(
        worker: ProfileActor,
        queue: :profile_default,
        args: %{"ap_id" => c1.ap_id},
        priority: 1
      )

      refute_enqueued(worker: ProfileActor, args: %{"ap_id" => throttled.ap_id})
      refute_enqueued(worker: ProfileActor, args: %{"ap_id" => c2.ap_id})

      assert :ok = ProfileActor.perform(%Oban.Job{args: %{"backfill" => true, "limit" => 2}})

      assert_enqueued(
        worker: ProfileActor,
        queue: :profile_default,
        args: %{"ap_id" => c2.ap_id},
        priority: 2
      )
    end
  end
end
