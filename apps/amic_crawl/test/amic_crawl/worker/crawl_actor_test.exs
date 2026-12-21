defmodule AmicCrawl.Worker.CrawlActorTest do
  @moduledoc """
  Tests for the Oban crawl worker.

  Jobs are executed explicitly via `Oban.Testing.perform_job/2` rather than by a
  running scheduler, so the suite is deterministic.
  """
  use AmicStore.DataCase, async: false

  use Oban.Testing, repo: AmicStore.Repo

  alias AmicActivitypub.Client
  alias AmicCrawl.Worker.CrawlActor
  alias AmicStore.{Actor, CrawlBudget, Follow, OptOut, Repo}

  defmodule OkClient do
    @moduledoc false
    def fetch_actor(url, _opts) do
      {:ok,
       Client.normalise_actor(%{
         "id" => url,
         "preferredUsername" => Path.basename(url),
         "following" => url <> "/following"
       })}
    end

    def fetch_collection(_url, _opts), do: {:ok, []}
  end

  defmodule RateLimitedClient do
    @moduledoc false
    def fetch_actor(url, _opts) do
      {:ok,
       Client.normalise_actor(%{
         "id" => url,
         "preferredUsername" => Path.basename(url),
         "following" => url <> "/following"
       })}
    end

    def fetch_collection(_url, _opts), do: {:error, {:http_status, 429}}
  end

  describe "queue_for/1" do
    test "derives a queue from the host" do
      assert CrawlActor.queue_for("https://mastodon.example/users/alice") ==
               "crawl_mastodon_example"
    end

    test "sanitises characters that are not identifier-safe" do
      assert CrawlActor.queue_for("https://sub.domain-x.example/u/a") ==
               "crawl_sub_domain_x_example"
    end

    test "falls back for unparseable URLs" do
      assert CrawlActor.queue_for("not a url") == "crawl_unknown"
    end

    test "different hosts get different queues" do
      refute CrawlActor.queue_for("https://a.example/x") ==
               CrawlActor.queue_for("https://b.example/x")
    end
  end

  describe "new_job/2" do
    test "builds a changeset with the url argument" do
      changeset = CrawlActor.new_job("https://a.example/alice")
      assert changeset.valid?
      assert changeset.changes.args == %{"url" => "https://a.example/alice"}
    end

    test "defaults to the configured crawl_default queue" do
      changeset = CrawlActor.new_job("https://a.example/alice")
      assert changeset.changes.queue == "crawl_default"
    end

    test "passes through crawl budgets" do
      changeset = CrawlActor.new_job("https://a.example/alice", max_depth: 1, max_actors: 10)

      assert changeset.changes.args == %{
               "url" => "https://a.example/alice",
               "max_depth" => 1,
               "max_actors" => 10
             }
    end

    test "omits nil budgets" do
      changeset = CrawlActor.new_job("https://a.example/alice", max_depth: nil)
      refute Map.has_key?(changeset.changes.args, "max_depth")
    end

    test "allows a queue override" do
      changeset = CrawlActor.new_job("https://a.example/alice", queue: "custom")
      assert changeset.changes.queue == "custom"
    end

    test "accepts a priority option" do
      changeset = CrawlActor.new_job("https://a.example/alice", priority: 2)
      assert changeset.changes.priority == 2
    end
  end

  describe "priority_for_circle/1" do
    test "maps crawl circles to Oban priorities 0..9" do
      assert CrawlActor.priority_for_circle(0) == 0
      assert CrawlActor.priority_for_circle(1) == 1
      assert CrawlActor.priority_for_circle(2) == 2
      assert CrawlActor.priority_for_circle(12) == 8
      assert CrawlActor.priority_for_circle(nil) == 9
    end
  end

  describe "perform/1" do
    test "returns :ok on a successful crawl" do
      job = %Oban.Job{
        args: %{
          "url" => "https://a.example/alice",
          "client" => "AmicCrawl.Worker.CrawlActorTest.OkClient"
        }
      }

      assert :ok = CrawlActor.perform(job)
    end

    test "persists the crawled actor" do
      job = %Oban.Job{
        args: %{
          "url" => "https://b.example/bob",
          "client" => "AmicCrawl.Worker.CrawlActorTest.OkClient",
          "robots" => "ignore",
          "budget" => "ignore"
        }
      }

      :ok = CrawlActor.perform(job)

      assert Repo.get_by(AmicStore.Actor, ap_id: "https://b.example/bob")
    end

    test "snoozes rather than blocking when rate limited" do
      # Exhaust the limiter for this host, then crawl a URL on it.
      host = "crowded.example"
      AmicCrawl.RateLimiter.reset()
      for _ <- 1..10, do: AmicCrawl.RateLimiter.acquire(host)

      job = %Oban.Job{
        args: %{
          "url" => "https://#{host}/users/x",
          "client" => "AmicCrawl.Worker.CrawlActorTest.OkClient",
          "robots" => "ignore",
          "budget" => "ignore"
        }
      }

      assert {:snooze, seconds} = CrawlActor.perform(job)
      assert seconds > 0
    end
  end

  describe "enqueueing" do
    test "a job can be inserted and found by args" do
      {:ok, _job} =
        "https://c.example/carol"
        |> CrawlActor.new_job()
        |> Oban.insert()

      assert_enqueued(worker: CrawlActor, args: %{"url" => "https://c.example/carol"})
    end

    test "jobs are unique on args within the period" do
      changeset = CrawlActor.new_job("https://d.example/dave")
      {:ok, _} = Oban.insert(changeset)

      # A second insert within the uniqueness window is ignored.
      assert {:ok, job} = Oban.insert(CrawlActor.new_job("https://d.example/dave"))
      assert job.conflict?
    end
  end

  describe "first-circle backfill" do
    defmodule FollowClient do
      @moduledoc false
      def fetch_actor(url, _opts) do
        {:ok,
         Client.normalise_actor(%{
           "id" => url,
           "preferredUsername" => Path.basename(url),
           "following" => url <> "/following"
         })}
      end

      def fetch_collection("https://seed.example/users/alice/following", _opts) do
        {:ok, ["https://friend.example/users/bob"]}
      end

      def fetch_collection(_url, _opts), do: {:ok, []}
    end

    defp insert_actor(ap_id, opts \\ []) do
      host = URI.parse(ap_id).host || "example.org"

      {:ok, actor} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: ap_id,
            host: host,
            discoverable: Keyword.get(opts, :discoverable, true),
            opted_out: Keyword.get(opts, :opted_out, false),
            active: Keyword.get(opts, :active, true),
            indexed_at: Keyword.get(opts, :indexed_at),
            follows_crawled_at: Keyword.get(opts, :follows_crawled_at),
            follows_attempted_at: Keyword.get(opts, :follows_attempted_at),
            crawl_circle: Keyword.get(opts, :crawl_circle)
          })
        )

      actor
    end

    defp follow(a, b) do
      {:ok, _} = Repo.insert(Follow.changeset(%Follow{}, %{follower_id: a.id, followee_id: b.id}))
    end

    test "marks follows_crawled_at on actors whose following collection was crawled, not at max_depth" do
      job = %Oban.Job{
        args: %{
          "url" => "https://seed.example/users/alice",
          "max_depth" => 1,
          "client" => Atom.to_string(FollowClient),
          "robots" => "ignore",
          "budget" => "ignore"
        }
      }

      assert :ok = CrawlActor.perform(job)

      alice = Repo.get_by!(Actor, ap_id: "https://seed.example/users/alice")
      bob = Repo.get_by!(Actor, ap_id: "https://friend.example/users/bob")

      assert alice.indexed_at != nil
      assert alice.follows_crawled_at != nil
      assert alice.crawl_circle == 0
      # Bob was visited at depth == max_depth (1), so his actor doc is indexed
      # and tagged as circle 1, but his follows were not crawled yet.
      assert bob.indexed_at != nil
      assert bob.follows_crawled_at == nil
      assert bob.crawl_circle == 1
    end

    test "uncrawled_first_circle_urls/1 returns uncrawled first-circle targets of crawled accounts" do
      now = DateTime.truncate(DateTime.utc_now(), :second)

      crawled = insert_actor("https://a.example/users/crawled", indexed_at: now)
      uncrawled_source = insert_actor("https://a.example/users/stub_source")

      stub_friend = insert_actor("https://b.example/users/stub_friend")
      # Even if ProfileActor already set indexed_at, follows_crawled_at is still nil.
      profiled_only = insert_actor("https://b.example/users/profiled_only", indexed_at: now)

      already_crawled =
        insert_actor("https://b.example/users/already_crawled",
          indexed_at: now,
          follows_crawled_at: now
        )

      hidden = insert_actor("https://b.example/users/hidden", discoverable: false)
      opted = insert_actor("https://b.example/users/opted")
      :ok = OptOut.register(opted.ap_id)
      orphan_friend = insert_actor("https://b.example/users/orphan_friend")

      follow(crawled, stub_friend)
      follow(crawled, profiled_only)
      follow(crawled, already_crawled)
      follow(crawled, hidden)
      follow(crawled, opted)
      follow(uncrawled_source, orphan_friend)

      urls = CrawlActor.uncrawled_first_circle_urls(20)

      assert stub_friend.ap_id in urls
      assert profiled_only.ap_id in urls
      refute already_crawled.ap_id in urls
      refute hidden.ap_id in urls
      refute opted.ap_id in urls
      refute orphan_friend.ap_id in urls
    end

    test "perform/1 with backfill_first_circle enqueues uncrawled first-circle accounts and skips exhausted hosts" do
      now = DateTime.truncate(DateTime.utc_now(), :second)
      crawled = insert_actor("https://seed.example/users/alice", indexed_at: now)
      friend = insert_actor("https://ok.example/users/bob")
      exhausted_host = "exhausted-#{System.unique_integer([:positive])}.example"
      throttled = insert_actor("https://#{exhausted_host}/users/carol")

      follow(crawled, friend)
      follow(crawled, throttled)

      # Exhaust daily budget for throttled's host.
      Application.put_env(:amic_crawl, :host_daily_limits, %{exhausted_host => 1})
      on_exit(fn -> Application.put_env(:amic_crawl, :host_daily_limits, %{}) end)
      assert :ok = CrawlBudget.consume(exhausted_host)

      assert :ok = CrawlActor.perform(%Oban.Job{args: %{"backfill_first_circle" => true}})

      assert_enqueued(
        worker: CrawlActor,
        args: %{"url" => friend.ap_id, "max_depth" => 1, "max_actors" => 40}
      )

      refute_enqueued(worker: CrawlActor, args: %{"url" => throttled.ap_id})
    end

    test "orders uncrawled actors strictly breadth-first by crawl_circle and skips recently attempted ones" do
      now = DateTime.truncate(DateTime.utc_now(), :second)
      stale_attempt = DateTime.add(now, -90_000, :second)

      c3 = insert_actor("https://d.example/users/circle3", crawl_circle: 3, indexed_at: now)
      c2 = insert_actor("https://c.example/users/circle2", crawl_circle: 2)
      c1 = insert_actor("https://b.example/users/circle1", crawl_circle: 1)
      c0 = insert_actor("https://a.example/users/circle0", crawl_circle: 0)

      recently_failed =
        insert_actor("https://b.example/users/recent_fail",
          crawl_circle: 1,
          follows_attempted_at: now
        )

      old_failed =
        insert_actor("https://b.example/users/old_fail",
          crawl_circle: 1,
          follows_attempted_at: stale_attempt
        )

      targets = CrawlActor.uncrawled_first_circle_targets(20)
      urls = Enum.map(targets, &elem(&1, 0))

      assert Enum.at(urls, 0) == c0.ap_id
      assert c1.ap_id in Enum.slice(urls, 1, 2)
      assert old_failed.ap_id in Enum.slice(urls, 1, 2)
      assert Enum.at(urls, 3) == c2.ap_id
      assert Enum.at(urls, 4) == c3.ap_id
      refute recently_failed.ap_id in urls
    end

    test "backfill sets Oban priority from crawl_circle and respects queue watermark" do
      c1 = insert_actor("https://b.example/users/c1", crawl_circle: 1)
      c2 = insert_actor("https://c.example/users/c2", crawl_circle: 2)

      assert :ok =
               CrawlActor.perform(%Oban.Job{
                 args: %{"backfill_first_circle" => true, "limit" => 1}
               })

      assert_enqueued(
        worker: CrawlActor,
        args: %{"url" => c1.ap_id, "max_depth" => 1, "max_actors" => 40},
        priority: 1
      )

      refute_enqueued(worker: CrawlActor, args: %{"url" => c2.ap_id})

      # Running again with limit 1 sees 1 active job and does not over-enqueue.
      assert :ok =
               CrawlActor.perform(%Oban.Job{
                 args: %{"backfill_first_circle" => true, "limit" => 1}
               })

      refute_enqueued(worker: CrawlActor, args: %{"url" => c2.ap_id})

      # Raising limit to 2 tops up the queue with circle 2 at priority 2.
      assert :ok =
               CrawlActor.perform(%Oban.Job{
                 args: %{"backfill_first_circle" => true, "limit" => 2}
               })

      assert_enqueued(
        worker: CrawlActor,
        args: %{"url" => c2.ap_id, "max_depth" => 1, "max_actors" => 40},
        priority: 2
      )
    end
  end
end
