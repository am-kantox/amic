defmodule AmicCrawl.CrawlerResumeTest do
  @moduledoc """
  Tests that a crawl resumes work it deferred.

  Without this, a large crawl never finishes: it reports what it skipped and
  then forgets it, so every run reaches the same wall.
  """
  use AmicStore.DataCase, async: false

  alias AmicActivitypub.Client
  alias AmicCrawl.{Crawler, RateLimiter}
  alias AmicStore.DeferredQueue

  @seed "https://a.example/alice"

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

  # A store that records calls in the test process.
  defmodule RecordingStore do
    @moduledoc false
    @behaviour AmicCrawl.Store

    @impl true
    def upsert_actor(doc) do
      send(self(), {:upsert_actor, doc.id})
      :ok
    end

    @impl true
    def insert_follow(_from, _to), do: :ok

    @impl true
    def defer_url(url, seed, opts) do
      send(self(), {:defer_url, url, seed, opts})
      :ok
    end

    @impl true
    def due_urls(_seed, _opts), do: []

    @impl true
    def resolve_url(url, seed) do
      send(self(), {:resolve_url, url, seed})
      :ok
    end
  end

  # A store that hands back a fixed set of due URLs.
  defmodule ResumingStore do
    @moduledoc false
    @behaviour AmicCrawl.Store

    @impl true
    def upsert_actor(doc) do
      send(self(), {:upsert_actor, doc.id})
      :ok
    end

    @impl true
    def insert_follow(_from, _to), do: :ok

    @impl true
    def defer_url(_url, _seed, _opts), do: :ok

    @impl true
    def due_urls(_seed, _opts) do
      [%{url: "https://b.example/resumed", depth: 1}]
    end

    @impl true
    def resolve_url(_url, _seed), do: :ok
  end

  setup do
    start_supervised!({RateLimiter, name: :resume_limiter, rate: 1000.0, burst: 1000})
    DeferredQueue.clear(@seed)
    on_exit(fn -> DeferredQueue.clear(@seed) end)
    :ok
  end

  defp drain do
    receive do
      _ -> drain()
    after
      0 -> :ok
    end
  end

  describe "persisting deferrals" do
    test "a rate-limited URL is recorded in the store" do
      drain()
      start_supervised!({RateLimiter, name: :tight, rate: 0.0001, burst: 1}, id: :tight)

      {:ok, result} =
        Crawler.crawl(@seed,
          client: OkClient,
          store: RecordingStore,
          rate_limiter: :tight,
          robots: :ignore,
          budget: :ignore,
          max_depth: 2
        )

      assert result.deferred != []
      assert_received {:defer_url, _url, @seed, opts}
      assert Keyword.get(opts, :reason) == "rate_limited"
    end

    test "a successful fetch resolves a previously deferred URL" do
      drain()

      {:ok, _} =
        Crawler.crawl(@seed,
          client: OkClient,
          store: RecordingStore,
          rate_limiter: :resume_limiter,
          robots: :ignore,
          budget: :ignore,
          max_depth: 0
        )

      assert_received {:resolve_url, @seed, @seed}
    end

    test "persist_deferred: false skips the store" do
      drain()
      start_supervised!({RateLimiter, name: :tight2, rate: 0.0001, burst: 1}, id: :tight2)

      {:ok, _} =
        Crawler.crawl(@seed,
          client: OkClient,
          store: RecordingStore,
          rate_limiter: :tight2,
          robots: :ignore,
          budget: :ignore,
          persist_deferred: false,
          max_depth: 2
        )

      refute_received {:defer_url, _, _, _}
    end
  end

  describe "resuming" do
    test "a crawl picks up URLs the store says are due" do
      drain()

      {:ok, _} =
        Crawler.crawl(@seed,
          client: OkClient,
          store: ResumingStore,
          rate_limiter: :resume_limiter,
          robots: :ignore,
          budget: :ignore,
          max_depth: 2
        )

      # The resumed URL was fetched, not just the seed.
      assert_received {:upsert_actor, "https://b.example/resumed"}
    end

    test "resume: false ignores the deferred queue" do
      drain()

      {:ok, _} =
        Crawler.crawl(@seed,
          client: OkClient,
          store: ResumingStore,
          rate_limiter: :resume_limiter,
          robots: :ignore,
          budget: :ignore,
          resume: false,
          max_depth: 2
        )

      refute_received {:upsert_actor, "https://b.example/resumed"}
    end
  end

  describe "with the Ecto store" do
    test "a deferral round-trips through Postgres" do
      # A budget of zero defers every URL, and the Ecto store persists it.
      Application.put_env(:amic_crawl, :host_daily_limits, %{"a.example" => 0})
      on_exit(fn -> Application.delete_env(:amic_crawl, :host_daily_limits) end)

      {:ok, result} =
        Crawler.crawl(@seed,
          client: OkClient,
          rate_limiter: :resume_limiter,
          robots: :ignore,
          max_depth: 1
        )

      assert result.deferred != []
      assert DeferredQueue.pending(@seed) >= 1
    end
  end
end
