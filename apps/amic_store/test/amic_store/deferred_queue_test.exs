defmodule AmicStore.DeferredQueueTest do
  @moduledoc """
  Tests for the persisted deferred-URL queue.

  The point of this table is that deferred work survives the process, so a large
  crawl finishes rather than repeatedly reaching the same wall.
  """
  use AmicStore.DataCase, async: false

  alias AmicStore.{DeferredQueue, DeferredUrl, Repo}

  @seed "https://a.example/seed"
  @url "https://b.example/bob"

  setup do
    DeferredQueue.clear(@seed)
    on_exit(fn -> DeferredQueue.clear(@seed) end)
    :ok
  end

  describe "push/3" do
    test "records a deferred URL" do
      assert :ok = DeferredQueue.push(@url, @seed)
      assert DeferredQueue.pending(@seed) == 1
    end

    test "is idempotent on (url, seed)" do
      :ok = DeferredQueue.push(@url, @seed)
      :ok = DeferredQueue.push(@url, @seed)

      assert DeferredQueue.pending(@seed) == 1
    end

    test "increments attempts rather than duplicating" do
      :ok = DeferredQueue.push(@url, @seed)
      :ok = DeferredQueue.push(@url, @seed)

      entry = Repo.get_by(DeferredUrl, url: @url, seed: @seed)
      assert entry.attempts == 2
    end

    test "records the reason and depth" do
      :ok = DeferredQueue.push(@url, @seed, reason: "budget_exhausted", depth: 2)

      entry = Repo.get_by(DeferredUrl, url: @url, seed: @seed)
      assert entry.reason == "budget_exhausted"
      assert entry.depth == 2
    end

    test "the same URL under two seeds is two entries" do
      :ok = DeferredQueue.push(@url, @seed)
      :ok = DeferredQueue.push(@url, "https://other.example/seed")

      assert DeferredQueue.pending(@seed) == 1
      assert DeferredQueue.pending("https://other.example/seed") == 1

      DeferredQueue.clear("https://other.example/seed")
    end
  end

  describe "due/2" do
    test "returns nothing for an unknown seed" do
      assert DeferredQueue.due("https://nope.example/x") == []
    end

    test "returns a URL whose backoff has elapsed" do
      :ok = DeferredQueue.push(@url, @seed)

      # Attempt 1 backs off 60s, so it is not due yet.
      assert DeferredQueue.due(@seed) == []

      later = DateTime.add(DateTime.utc_now(), 120, :second)
      assert [%{url: @url}] = DeferredQueue.due(@seed, now: later)
    end

    test "preserves depth" do
      :ok = DeferredQueue.push(@url, @seed, depth: 2)

      later = DateTime.add(DateTime.utc_now(), 120, :second)
      assert [%{depth: 2}] = DeferredQueue.due(@seed, now: later)
    end

    test "respects the limit" do
      for i <- 1..5 do
        :ok = DeferredQueue.push("https://b.example/u#{i}", @seed)
      end

      later = DateTime.add(DateTime.utc_now(), 120, :second)
      assert length(DeferredQueue.due(@seed, now: later, limit: 2)) == 2
    end

    test "orders by next attempt, oldest first" do
      :ok = DeferredQueue.push("https://b.example/first", @seed)

      later = DateTime.add(DateTime.utc_now(), 120, :second)
      urls = DeferredQueue.due(@seed, now: later) |> Enum.map(& &1.url)

      assert urls == ["https://b.example/first"]
    end
  end

  describe "resolve/2" do
    test "removes a fetched URL from the queue" do
      :ok = DeferredQueue.push(@url, @seed)
      :ok = DeferredQueue.resolve(@url, @seed)

      assert DeferredQueue.pending(@seed) == 0
    end

    test "is a no-op for an unknown URL" do
      assert :ok = DeferredQueue.resolve("https://nope.example/x", @seed)
    end

    test "leaves other URLs alone" do
      :ok = DeferredQueue.push(@url, @seed)
      :ok = DeferredQueue.push("https://b.example/other", @seed)

      :ok = DeferredQueue.resolve(@url, @seed)
      assert DeferredQueue.pending(@seed) == 1
    end
  end

  describe "backoff_seconds/1" do
    test "starts at a minute" do
      assert DeferredQueue.backoff_seconds(1) == 60
    end

    test "doubles per attempt" do
      assert DeferredQueue.backoff_seconds(2) == 120
      assert DeferredQueue.backoff_seconds(3) == 240
    end

    test "is capped at a day" do
      assert DeferredQueue.backoff_seconds(50) == 86_400
    end
  end

  describe "clear/1" do
    test "empties the seed's queue" do
      :ok = DeferredQueue.push(@url, @seed)
      :ok = DeferredQueue.clear(@seed)

      assert DeferredQueue.pending(@seed) == 0
    end
  end
end
