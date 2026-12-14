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
end
