defmodule AmicApi.HourlyLimitTest do
  @moduledoc """
  Tests for the once-per-hour gate.

  This protects our own database from external callers, not other people's
  servers — a different concern from `AmicCrawl.RateLimiter`.
  """
  use AmicStore.DataCase, async: false

  alias AmicApi.HourlyLimit
  alias AmicStore.RequestWindow

  setup do
    # The limiter is started by the application; starting it again would be a
    # duplicate child.
    unless Process.whereis(HourlyLimit) do
      start_supervised!(HourlyLimit)
    end

    HourlyLimit.clear()
    RequestWindow.clear()

    on_exit(fn ->
      HourlyLimit.clear()
      RequestWindow.clear()
    end)

    :ok
  end

  describe "acquire/2" do
    test "the first request is admitted" do
      assert :ok = HourlyLimit.acquire("https://a.example/alice")
    end

    test "the second request in the window is rejected" do
      :ok = HourlyLimit.acquire("https://a.example/alice")

      assert {:error, :rate_limited, retry_after} =
               HourlyLimit.acquire("https://a.example/alice")

      assert retry_after > 0
      assert retry_after <= 3_600
    end

    test "different keys are independent" do
      :ok = HourlyLimit.acquire("https://a.example/alice")
      assert :ok = HourlyLimit.acquire("https://b.example/bob")
    end

    test "the window expires" do
      # Both tiers must be advanced together: the local tier uses the injected
      # monotonic `now`, the shared tier uses a wall clock.
      now = 1_000_000
      wall = ~U[2026-12-14 12:00:00Z]

      :ok = HourlyLimit.acquire("k", window_seconds: 60, now: now, wall_now: wall)

      # Still inside the window.
      assert {:error, :rate_limited, _} =
               HourlyLimit.acquire("k",
                 window_seconds: 60,
                 now: now + 59,
                 wall_now: DateTime.add(wall, 59, :second)
               )

      # Past it.
      assert :ok =
               HourlyLimit.acquire("k",
                 window_seconds: 60,
                 now: now + 61,
                 wall_now: DateTime.add(wall, 61, :second)
               )
    end

    test "retry_after counts down" do
      now = 1_000_000
      :ok = HourlyLimit.acquire("k", window_seconds: 60, now: now)

      assert HourlyLimit.retry_after("k", now: now) == 60
      assert HourlyLimit.retry_after("k", now: now + 30) == 30
      assert HourlyLimit.retry_after("k", now: now + 60) == 0
    end
  end

  describe "retry_after/2" do
    test "returns 0 for an unseen key" do
      assert HourlyLimit.retry_after("never") == 0
    end
  end

  describe "window_seconds/0" do
    test "defaults to an hour" do
      assert HourlyLimit.window_seconds() == 3_600
    end

    test "honours configuration" do
      Application.put_env(:amic_api, :graph_request_window_seconds, 120)
      on_exit(fn -> Application.delete_env(:amic_api, :graph_request_window_seconds) end)

      assert HourlyLimit.window_seconds() == 120
    end
  end

  describe "shared tier" do
    test "a claim in the database blocks a node that has no local state" do
      # Simulate a second node: clear the local tier only, leaving the shared
      # row. A node that has never seen this key must still refuse it.
      :ok = HourlyLimit.acquire("shared-key")
      :ets.delete_all_objects(:amic_hourly_limit)

      assert {:error, :rate_limited, retry_after} = HourlyLimit.acquire("shared-key")
      assert retry_after > 0
    end

    test "the shared row is written on admission" do
      :ok = HourlyLimit.acquire("written-key")
      assert AmicStore.RequestWindow.retry_after("written-key") > 0
    end

    test "clear/0 removes both tiers" do
      :ok = HourlyLimit.acquire("both-key")
      :ok = HourlyLimit.clear()

      assert AmicStore.RequestWindow.retry_after("both-key") == 0
      assert :ok = HourlyLimit.acquire("both-key")
    end
  end
end
