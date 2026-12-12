defmodule AmicApi.KeyCacheTest do
  @moduledoc """
  Tests for the public-key cache.

  The cache exists so a busy inbox does not re-fetch every remote key on every
  request. The important properties are that a hit avoids the fetcher, a miss
  calls it, and failures are never cached.
  """
  use ExUnit.Case, async: false

  alias AmicApi.KeyCache

  setup do
    KeyCache.clear()
    on_exit(&KeyCache.clear/0)
    :ok
  end

  describe "fetch/2" do
    test "calls the fetcher on a miss" do
      fetcher = fn key_id -> {:ok, "PEM for #{key_id}"} end

      assert {:ok, "PEM for https://a.example/alice#main-key"} =
               KeyCache.fetch("https://a.example/alice#main-key", fetcher)
    end

    test "does not call the fetcher on a hit" do
      parent = self()

      fetcher = fn key_id ->
        send(parent, {:fetched, key_id})
        {:ok, "PEM"}
      end

      KeyCache.fetch("https://a.example/bob#main-key", fetcher)
      KeyCache.fetch("https://a.example/bob#main-key", fetcher)

      assert_received {:fetched, "https://a.example/bob#main-key"}
      refute_received {:fetched, "https://a.example/bob#main-key"}
    end

    test "caches distinct keys separately" do
      fetcher = fn key_id -> {:ok, "PEM:" <> key_id} end

      assert {:ok, "PEM:one"} = KeyCache.fetch("one", fetcher)
      assert {:ok, "PEM:two"} = KeyCache.fetch("two", fetcher)
      assert {:ok, "PEM:one"} = KeyCache.fetch("one", fetcher)
    end

    test "does not cache failures" do
      parent = self()

      fetcher = fn key_id ->
        send(parent, {:fetched, key_id})
        {:error, :network_down}
      end

      assert {:error, :network_down} = KeyCache.fetch("https://a.example/x#k", fetcher)
      assert {:error, :network_down} = KeyCache.fetch("https://a.example/x#k", fetcher)

      # Both calls reached the fetcher: a transient failure is not pinned.
      assert_received {:fetched, "https://a.example/x#k"}
      assert_received {:fetched, "https://a.example/x#k"}
    end

    test "a failure followed by a success caches the success" do
      parent = self()

      fetcher = fn key_id ->
        send(parent, {:fetched, key_id})

        case Process.get(:attempts, 0) do
          0 ->
            Process.put(:attempts, 1)
            {:error, :transient}

          _ ->
            {:ok, "PEM"}
        end
      end

      assert {:error, :transient} = KeyCache.fetch("k", fetcher)
      assert {:ok, "PEM"} = KeyCache.fetch("k", fetcher)
      # Third call is a hit.
      assert {:ok, "PEM"} = KeyCache.fetch("k", fetcher)

      assert_received {:fetched, "k"}
      assert_received {:fetched, "k"}
      refute_received {:fetched, "k"}
    end

    test "rejects a fetcher returning a non-binary pem" do
      fetcher = fn _key_id -> {:ok, nil} end

      assert {:error, {:unexpected_fetcher_result, {:ok, nil}}} = KeyCache.fetch("k", fetcher)
    end

    test "rejects a fetcher returning an unexpected shape" do
      fetcher = fn _key_id -> :nonsense end

      assert {:error, {:unexpected_fetcher_result, :nonsense}} = KeyCache.fetch("k", fetcher)
    end
  end

  describe "lookup/1" do
    test "returns :miss for an unknown key" do
      assert KeyCache.lookup("never-seen") == :miss
    end

    test "returns the cached pem" do
      KeyCache.fetch("k", fn _ -> {:ok, "PEM"} end)
      assert KeyCache.lookup("k") == {:ok, "PEM"}
    end

    test "returns :miss once the entry expires" do
      Application.put_env(:amic_api, :key_cache_ttl_seconds, 0)
      on_exit(fn -> Application.delete_env(:amic_api, :key_cache_ttl_seconds) end)

      KeyCache.fetch("k", fn _ -> {:ok, "PEM"} end)

      # TTL 0 means the entry is already expired.
      assert KeyCache.lookup("k") == :miss
    end
  end

  describe "clear/0" do
    test "empties the cache" do
      KeyCache.fetch("k", fn _ -> {:ok, "PEM"} end)
      assert KeyCache.lookup("k") == {:ok, "PEM"}

      KeyCache.clear()
      assert KeyCache.lookup("k") == :miss
    end
  end
end
