defmodule AmicCrawl.CrawlerTest do
  @moduledoc """
  Crawler traversal tests.

  Uses fake client and store modules so frontier, budget, and politeness logic
  is exercised without a network or a database.
  """
  use ExUnit.Case, async: false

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

  defp crawl(opts) do
    Crawler.crawl(
      "https://a.example/alice",
      Keyword.merge(
        [client: FakeClient, store: FakeStore, rate_limiter: :crawl_limiter],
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
    test "defers rather than blocking when a host is busy" do
      # One-token bucket on a single-host graph: the seed consumes the token, so
      # the following-collection request is deferred rather than blocking.
      start_supervised!({RateLimiter, name: :tight_limiter, rate: 0.0001, burst: 1}, id: :tight)

      assert {:ok, result} =
               Crawler.crawl("https://a.example/alice",
                 client: SingleHostClient,
                 store: FakeStore,
                 rate_limiter: :tight_limiter,
                 max_depth: 2
               )

      assert result.stopped == :rate_limited
      assert result.deferred != []
    end
  end
end
