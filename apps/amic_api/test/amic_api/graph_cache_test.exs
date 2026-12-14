defmodule AmicApi.GraphCacheTest do
  @moduledoc """
  Tests for the hourly graph cache.

  The cache exists so an unauthenticated endpoint cannot be used to make the
  server rebuild a graph per request.
  """
  use ExUnit.Case, async: false

  alias AmicApi.GraphCache

  setup do
    GraphCache.clear()
    on_exit(&GraphCache.clear/0)
    :ok
  end

  describe "fetch/2" do
    test "computes on a miss" do
      assert {:ok, :computed} = GraphCache.fetch(:key, fn -> {:ok, :computed} end)
    end

    test "does not recompute on a hit" do
      parent = self()

      fun = fn ->
        send(parent, :computed)
        {:ok, :value}
      end

      GraphCache.fetch(:key, fun)
      GraphCache.fetch(:key, fun)

      assert_received :computed
      refute_received :computed
    end

    test "returns the cached value on a hit" do
      GraphCache.fetch(:key, fn -> {:ok, :first} end)
      assert {:ok, :first} = GraphCache.fetch(:key, fn -> {:ok, :second} end)
    end

    test "does not cache a failure" do
      parent = self()

      fun = fn ->
        send(parent, :computed)
        {:error, :transient}
      end

      assert {:error, :transient} = GraphCache.fetch(:key, fun)
      assert {:error, :transient} = GraphCache.fetch(:key, fun)

      # Both calls reached the function: a transient failure is not pinned.
      assert_received :computed
      assert_received :computed
    end

    test "a failure followed by a success caches the success" do
      parent = self()

      fun = fn ->
        send(parent, :computed)

        case Process.get(:attempts, 0) do
          0 ->
            Process.put(:attempts, 1)
            {:error, :transient}

          _ ->
            {:ok, :value}
        end
      end

      assert {:error, :transient} = GraphCache.fetch(:key, fun)
      assert {:ok, :value} = GraphCache.fetch(:key, fun)
      assert {:ok, :value} = GraphCache.fetch(:key, fun)

      assert_received :computed
      assert_received :computed
      refute_received :computed
    end

    test "caches distinct keys separately" do
      GraphCache.fetch(:a, fn -> {:ok, :one} end)
      GraphCache.fetch(:b, fn -> {:ok, :two} end)

      assert {:ok, :one} = GraphCache.fetch(:a, fn -> {:ok, :wrong} end)
      assert {:ok, :two} = GraphCache.fetch(:b, fn -> {:ok, :wrong} end)
    end
  end

  describe "lookup/1" do
    test "returns :miss for an unknown key" do
      assert GraphCache.lookup(:nope) == :miss
    end

    test "returns the cached value" do
      GraphCache.fetch(:key, fn -> {:ok, :value} end)
      assert GraphCache.lookup(:key) == {:ok, {:ok, :value}}
    end

    test "returns :miss once expired" do
      Application.put_env(:amic_api, :graph_cache_ttl_seconds, 0)
      on_exit(fn -> Application.delete_env(:amic_api, :graph_cache_ttl_seconds) end)

      GraphCache.fetch(:key, fn -> {:ok, :value} end)
      assert GraphCache.lookup(:key) == :miss
    end
  end

  describe "ttl_seconds/0" do
    test "defaults to an hour" do
      assert GraphCache.ttl_seconds() == 3_600
    end

    test "honours configuration" do
      Application.put_env(:amic_api, :graph_cache_ttl_seconds, 60)
      on_exit(fn -> Application.delete_env(:amic_api, :graph_cache_ttl_seconds) end)

      assert GraphCache.ttl_seconds() == 60
    end
  end

  describe "clear/0" do
    test "empties the cache" do
      GraphCache.fetch(:key, fn -> {:ok, :value} end)
      GraphCache.clear()

      assert GraphCache.lookup(:key) == :miss
    end
  end

  describe "size bound" do
    test "the table never exceeds the configured maximum" do
      Application.put_env(:amic_api, :graph_cache_max_entries, 20)
      on_exit(fn -> Application.delete_env(:amic_api, :graph_cache_max_entries) end)

      for i <- 1..100 do
        GraphCache.fetch({:key, i}, fn -> {:ok, i} end)
      end

      assert GraphCache.size() <= 20
    end

    test "eviction leaves the cache usable" do
      Application.put_env(:amic_api, :graph_cache_max_entries, 10)
      on_exit(fn -> Application.delete_env(:amic_api, :graph_cache_max_entries) end)

      for i <- 1..50, do: GraphCache.fetch({:key, i}, fn -> {:ok, i} end)

      # A fresh key still works after eviction pressure.
      assert {:ok, :fresh} = GraphCache.fetch(:fresh, fn -> {:ok, :fresh} end)
    end

    test "max_entries/0 defaults to a bound" do
      assert GraphCache.max_entries() > 0
    end
  end

  describe "invalidate_actor/1" do
    test "drops entries mentioning the actor" do
      GraphCache.fetch({:suggestions, "https://a.example/alice", [], [], 10}, fn ->
        {:ok, :alice}
      end)

      GraphCache.fetch({:suggestions, "https://b.example/bob", [], [], 10}, fn ->
        {:ok, :bob}
      end)

      GraphCache.invalidate_actor("https://a.example/alice")

      assert GraphCache.lookup({:suggestions, "https://a.example/alice", [], [], 10}) == :miss
      assert {:ok, _} = GraphCache.lookup({:suggestions, "https://b.example/bob", [], [], 10})
    end

    test "drops entries where the actor appears in a nested list" do
      GraphCache.fetch({:graph, "https://a.example/alice", ["ca"]}, fn -> {:ok, :view} end)
      GraphCache.invalidate_actor("https://a.example/alice")

      assert GraphCache.lookup({:graph, "https://a.example/alice", ["ca"]}) == :miss
    end

    test "drops another user's cached suggestions that mention the opted-out actor" do
      coll =
        AmicCore.Suggestion.new("https://a.example/alice", [
          {"https://b.example/bob", 0.9, ["shares subscriptions with you"]}
        ])

      GraphCache.fetch({:suggestions, "https://a.example/alice", [], [], 10}, fn ->
        {:ok, coll}
      end)

      GraphCache.invalidate_actor("https://b.example/bob")

      assert GraphCache.lookup({:suggestions, "https://a.example/alice", [], [], 10}) == :miss
    end

    test "leaves unrelated entries alone" do
      GraphCache.fetch(:unrelated, fn -> {:ok, :value} end)
      GraphCache.invalidate_actor("https://a.example/alice")

      assert {:ok, _} = GraphCache.lookup(:unrelated)
    end

    test "is a no-op for an actor with no entries" do
      GraphCache.fetch(:key, fn -> {:ok, :value} end)
      :ok = GraphCache.invalidate_actor("https://nobody.example/x")

      assert {:ok, _} = GraphCache.lookup(:key)
    end
  end
end
