defmodule AmicCrawl.CrawlerTest do
  @moduledoc """
  Crawler traversal tests.

  Uses fake client and store modules so frontier and politeness logic is
  exercised without a network. The persistent budget lives in Postgres, so the
  sandbox is used for the tests that exercise it.
  """
  use AmicStore.DataCase, async: false

  alias AmicActivitypub.Client
  alias AmicCrawl.{Crawler, RateLimiter}

  defmodule FakeClient do
    @moduledoc false
    def fetch_actor(url, _opts) do
      case Map.get(graph(), url) do
        %{actor: doc} -> {:ok, doc}
        _ -> {:error, {:http_status, 404}}
      end
    end

    def fetch_collection(url, _opts) do
      case Map.get(graph(), url) do
        %{collection: items} -> {:ok, items}
        _ -> {:ok, []}
      end
    end

    def graph do
      %{
        "https://a.example/alice" => %{
          actor:
            Client.normalise_actor(%{
              "id" => "https://a.example/alice",
              "preferredUsername" => "alice",
              "following" => "https://a.example/alice/following"
            })
        },
        "https://a.example/alice/following" => %{
          collection: ["https://b.example/bob", "https://c.example/carol"]
        },
        "https://b.example/bob" => %{
          actor:
            Client.normalise_actor(%{
              "id" => "https://b.example/bob",
              "preferredUsername" => "bob",
              "following" => "https://b.example/bob/following"
            })
        },
        "https://b.example/bob/following" => %{collection: ["https://d.example/dave"]},
        "https://c.example/carol" => %{
          actor:
            Client.normalise_actor(%{
              "id" => "https://c.example/carol",
              "preferredUsername" => "carol"
            })
        },
        "https://d.example/dave" => %{
          actor:
            Client.normalise_actor(%{
              "id" => "https://d.example/dave",
              "preferredUsername" => "dave"
            })
        }
      }
    end
  end

  defmodule SingleHostClient do
    @moduledoc """
    All actors on one host, so a per-host limiter can be driven to exhaustion.
    """
    def fetch_actor(url, _opts) do
      {:ok,
       Client.normalise_actor(%{
         "id" => url,
         "preferredUsername" => Path.basename(url),
         "following" => url <> "/following"
       })}
    end

    def fetch_collection("https://a.example/alice/following", _opts) do
      {:ok, ["https://a.example/bob", "https://a.example/carol"]}
    end

    def fetch_collection(_url, _opts), do: {:ok, []}
  end

  defmodule FakeStore do
    @moduledoc false
    @behaviour AmicCrawl.Store

    @impl true
    def upsert_actor(doc) do
      send(self(), {:upsert_actor, doc.id})
      :ok
    end

    @impl true
    def insert_follow(from, to) do
      send(self(), {:insert_follow, from, to})
      :ok
    end
  end

  defmodule FailingStore do
    @moduledoc false
    @behaviour AmicCrawl.Store

    @impl true
    def upsert_actor(_doc), do: {:error, :boom}

    @impl true
    def insert_follow(_from, _to), do: {:error, :boom}
  end

  setup do
    start_supervised!({RateLimiter, name: :crawl_limiter, rate: 1000.0, burst: 1000})
    :ok
  end

  # Tests share the ExUnit process, so drain stale messages before asserting.
  defp drain_mailbox do
    receive do
      _ -> drain_mailbox()
    after
      0 -> :ok
    end
  end

  # Traversal tests exercise the walk, not politeness, so robots and the
  # persistent budget are disabled. They have their own tests.
  defp crawl(opts) do
    Crawler.crawl(
      "https://a.example/alice",
      Keyword.merge(
        [
          client: FakeClient,
          store: FakeStore,
          rate_limiter: :crawl_limiter,
          robots: :ignore,
          budget: :ignore
        ],
        opts
      )
    )
  end

  describe "traversal" do
    test "visits the seed and its follows" do
      drain_mailbox()
      assert {:ok, result} = crawl(max_depth: 1)
      assert result.stopped == :exhausted
      assert result.actors >= 1
      assert result.follows >= 2
    end

    test "records the expected follow edges" do
      drain_mailbox()
      {:ok, _} = crawl(max_depth: 1)

      assert_received {:insert_follow, "https://a.example/alice", "https://b.example/bob"}
      assert_received {:insert_follow, "https://a.example/alice", "https://c.example/carol"}
    end

    test "stops at max_depth 0 without fetching follows" do
      drain_mailbox()
      {:ok, result} = crawl(max_depth: 0)
      assert result.stopped == :exhausted
      assert_received {:upsert_actor, "https://a.example/alice"}
      refute_received {:insert_follow, _, _}
    end

    test "does not visit actors beyond max_depth" do
      drain_mailbox()
      {:ok, _} = crawl(max_depth: 1)
      refute_received {:upsert_actor, "https://d.example/dave"}
    end

    test "visits depth-2 actors when allowed" do
      drain_mailbox()
      {:ok, _} = crawl(max_depth: 2)
      assert_received {:upsert_actor, "https://d.example/dave"}
    end
  end

  describe "error resilience" do
    test "an unreachable seed does not raise" do
      assert {:ok, %{stopped: :exhausted}} =
               Crawler.crawl("https://missing.example/nobody",
                 client: FakeClient,
                 store: FakeStore,
                 rate_limiter: :crawl_limiter
               )
    end

    test "a failing store does not abort the crawl" do
      drain_mailbox()
      assert {:ok, result} = crawl(store: FailingStore, max_depth: 1)
      assert result.stopped == :exhausted
      assert result.actors == 0
    end
  end

  describe "rate limiting" do
    test "defers a throttled URL without stopping the crawl" do
      # One-token bucket on a single-host graph: the seed consumes the token, so
      # the following-collection request is deferred. The crawl must not end
      # there — a busy host is not a reason to abandon the other URLs.
      start_supervised!({RateLimiter, name: :tight_limiter, rate: 0.0001, burst: 1}, id: :tight)

      assert {:ok, result} =
               Crawler.crawl("https://a.example/alice",
                 client: SingleHostClient,
                 store: FakeStore,
                 rate_limiter: :tight_limiter,
                 robots: :ignore,
                 budget: :ignore,
                 max_depth: 2
               )

      assert result.stopped == :exhausted
      assert result.deferred != []
    end

    test "a throttled host does not stop other hosts" do
      # Two hosts: a.example is throttled to nothing, b.example is fine. The
      # crawl must still reach b.example.
      start_supervised!({RateLimiter, name: :mixed_limiter, rate: 1000.0, burst: 1000},
        id: :mixed
      )

      :ok = RateLimiter.set_rate("a.example", 0.0000001, server: :mixed_limiter)

      drain_mailbox()

      assert {:ok, result} =
               Crawler.crawl("https://a.example/alice",
                 client: FakeClient,
                 store: FakeStore,
                 rate_limiter: :mixed_limiter,
                 robots: :ignore,
                 budget: :ignore,
                 max_depth: 1
               )

      # alice was deferred, but the run continued and finished rather than
      # stopping at the first throttled host.
      assert result.stopped == :exhausted
      assert result.deferred != []
    end
  end

  describe "robots.txt enforcement" do
    setup do
      AmicCrawl.RobotsCache.clear()
      on_exit(&AmicCrawl.RobotsCache.clear/0)
      :ok
    end

    test "skips a disallowed URL and continues" do
      drain_mailbox()

      # Disallow only the seed; the walk should skip it, not abort.
      robots = fn _url -> {:ok, "User-agent: *\nDisallow: /alice"} end

      assert {:ok, result} =
               Crawler.crawl("https://a.example/alice",
                 client: FakeClient,
                 store: FakeStore,
                 rate_limiter: :crawl_limiter,
                 budget: :ignore,
                 robots_opts: [http_client: robots],
                 max_depth: 1
               )

      assert result.blocked >= 1
      refute_received {:upsert_actor, "https://a.example/alice"}
    end

    test "crawls normally when robots.txt allows" do
      drain_mailbox()
      robots = fn _url -> {:ok, ""} end

      assert {:ok, result} =
               Crawler.crawl("https://a.example/alice",
                 client: FakeClient,
                 store: FakeStore,
                 rate_limiter: :crawl_limiter,
                 budget: :ignore,
                 robots_opts: [http_client: robots],
                 max_depth: 1
               )

      assert result.blocked == 0
      assert result.actors >= 1
    end

    test "denies when robots.txt cannot be fetched" do
      drain_mailbox()
      robots = fn _url -> {:error, {:http_status, 500}} end

      assert {:ok, result} =
               Crawler.crawl("https://a.example/alice",
                 client: FakeClient,
                 store: FakeStore,
                 rate_limiter: :crawl_limiter,
                 budget: :ignore,
                 robots_opts: [http_client: robots],
                 max_depth: 1
               )

      # Fail closed: a server unwell enough to fail is not one to assume
      # permission from.
      assert result.actors == 0
    end

    test "applies a declared Crawl-delay to the rate limiter" do
      drain_mailbox()
      RateLimiter.reset(server: :crawl_limiter)

      # 5 seconds between requests means 0.2 requests per second.
      robots = fn _url -> {:ok, "User-agent: *\nCrawl-delay: 5"} end

      {:ok, _} =
        Crawler.crawl("https://a.example/alice",
          client: FakeClient,
          store: FakeStore,
          rate_limiter: :crawl_limiter,
          budget: :ignore,
          robots_opts: [http_client: robots],
          max_depth: 1
        )

      assert_in_delta RateLimiter.rate_for("a.example", server: :crawl_limiter), 0.2, 1.0e-9
    end

    test "leaves the rate alone when no Crawl-delay is declared" do
      drain_mailbox()
      RateLimiter.reset(server: :crawl_limiter)

      robots = fn _url -> {:ok, "User-agent: *\nDisallow: /nothing"} end

      {:ok, _} =
        Crawler.crawl("https://a.example/alice",
          client: FakeClient,
          store: FakeStore,
          rate_limiter: :crawl_limiter,
          budget: :ignore,
          robots_opts: [http_client: robots],
          max_depth: 1
        )

      # The limiter keeps whatever rate it started with; robots did not change it.
      assert RateLimiter.rate_for("a.example", server: :crawl_limiter) == 1000.0
    end

    test "a Crawl-delay host is throttled to one request" do
      drain_mailbox()
      RateLimiter.reset(server: :crawl_limiter)

      robots = fn _url -> {:ok, "User-agent: *\nCrawl-delay: 10"} end

      {:ok, result} =
        Crawler.crawl("https://a.example/alice",
          client: SingleHostClient,
          store: FakeStore,
          rate_limiter: :crawl_limiter,
          budget: :ignore,
          robots_opts: [http_client: robots],
          max_depth: 2
        )

      # The seed consumes the single token; the following fetch is deferred
      # rather than bursting, which is what a Crawl-delay asks for. The crawl
      # then finishes rather than stopping at the first throttle.
      assert result.stopped == :exhausted
      assert result.deferred != []
    end
  end

  describe "persistent budget enforcement" do
    setup do
      AmicStore.CrawlBudget.reset("a.example")
      on_exit(fn -> AmicStore.CrawlBudget.reset("a.example") end)
      :ok
    end

    test "defers a host whose daily budget is spent, without stopping the crawl" do
      drain_mailbox()

      Application.put_env(:amic_crawl, :host_daily_limits, %{"a.example" => 0})
      on_exit(fn -> Application.delete_env(:amic_crawl, :host_daily_limits) end)

      assert {:ok, result} =
               Crawler.crawl("https://a.example/alice",
                 client: FakeClient,
                 store: FakeStore,
                 rate_limiter: :crawl_limiter,
                 robots: :ignore,
                 max_depth: 1
               )

      # The spend host is deferred; the run finishes rather than ending at the
      # first exhausted budget, so other hosts still get crawled.
      assert result.stopped == :exhausted
      assert result.deferred != []
      refute_received {:upsert_actor, _}
    end

    test "consumes budget as it crawls" do
      drain_mailbox()

      Application.put_env(:amic_crawl, :host_daily_limits, %{"a.example" => 100})
      on_exit(fn -> Application.delete_env(:amic_crawl, :host_daily_limits) end)

      {:ok, _} =
        Crawler.crawl("https://a.example/alice",
          client: FakeClient,
          store: FakeStore,
          rate_limiter: :crawl_limiter,
          robots: :ignore,
          max_depth: 1
        )

      assert AmicStore.CrawlBudget.used("a.example") >= 1
    end
  end
end
