defmodule AmicCrawl.RobotsCacheTest do
  use ExUnit.Case, async: false

  alias AmicCrawl.RobotsCache

  setup do
    RobotsCache.clear()
    on_exit(&RobotsCache.clear/0)
    :ok
  end

  describe "fetch/2" do
    test "fetches on a miss" do
      fetcher = fn url -> {:ok, "for #{url}"} end

      assert {:ok, "for https://a.example/robots.txt"} =
               RobotsCache.fetch("a.example", fetcher)
    end

    test "does not re-fetch on a hit" do
      parent = self()

      fetcher = fn url ->
        send(parent, {:fetched, url})
        {:ok, "body"}
      end

      RobotsCache.fetch("a.example", fetcher)
      RobotsCache.fetch("a.example", fetcher)

      assert_received {:fetched, "https://a.example/robots.txt"}
      refute_received {:fetched, "https://a.example/robots.txt"}
    end

    test "caches hosts independently" do
      fetcher = fn url -> {:ok, "body for " <> url} end

      assert {:ok, "body for https://a.example/robots.txt"} =
               RobotsCache.fetch("a.example", fetcher)

      assert {:ok, "body for https://b.example/robots.txt"} =
               RobotsCache.fetch("b.example", fetcher)
    end

    test "caches failures with a shorter TTL" do
      parent = self()

      fetcher = fn url ->
        send(parent, {:fetched, url})
        {:error, {:http_status, 500}}
      end

      assert {:error, {:http_status, 500}} = RobotsCache.fetch("a.example", fetcher)
      # Cached, so the second call does not reach the fetcher.
      assert {:error, {:http_status, 500}} = RobotsCache.fetch("a.example", fetcher)

      assert_received {:fetched, "https://a.example/robots.txt"}
      refute_received {:fetched, "https://a.example/robots.txt"}
    end

    test "rejects a non-binary body" do
      fetcher = fn _url -> {:ok, nil} end

      assert {:error, {:unexpected_fetcher_result, {:ok, nil}}} =
               RobotsCache.fetch("a.example", fetcher)
    end

    test "rejects an unexpected fetcher result" do
      fetcher = fn _url -> :nonsense end

      assert {:error, {:unexpected_fetcher_result, :nonsense}} =
               RobotsCache.fetch("a.example", fetcher)
    end
  end

  describe "lookup/1" do
    test "returns :miss for an unknown host" do
      assert RobotsCache.lookup("never.example") == :miss
    end

    test "returns the cached body" do
      RobotsCache.fetch("a.example", fn _ -> {:ok, "body"} end)
      assert RobotsCache.lookup("a.example") == {:ok, "body"}
    end

    test "returns :miss once expired" do
      Application.put_env(:amic_crawl, :robots_ttl_seconds, 0)
      on_exit(fn -> Application.delete_env(:amic_crawl, :robots_ttl_seconds) end)

      RobotsCache.fetch("a.example", fn _ -> {:ok, "body"} end)
      assert RobotsCache.lookup("a.example") == :miss
    end
  end

  describe "clear/0" do
    test "empties the cache" do
      RobotsCache.fetch("a.example", fn _ -> {:ok, "body"} end)
      RobotsCache.clear()
      assert RobotsCache.lookup("a.example") == :miss
    end
  end
end
