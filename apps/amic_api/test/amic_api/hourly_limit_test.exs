defmodule AmicApi.HourlyLimitTest do
  @moduledoc """
  Tests for the once-per-hour gate.

  This protects our own database from external callers, not other people's
  servers — a different concern from `AmicCrawl.RateLimiter`.
  """
  use ExUnit.Case, async: false

  alias AmicApi.HourlyLimit

  setup do
    # The limiter is started by the application; starting it again would be a
    # duplicate child.
    unless Process.whereis(HourlyLimit) do
      start_supervised!(HourlyLimit)
    end

    HourlyLimit.clear()
    on_exit(&HourlyLimit.clear/0)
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
      now = 1_000_000
      :ok = HourlyLimit.acquire("k", window_seconds: 60, now: now)

      # Still inside the window.
      assert {:error, :rate_limited, _} =
               HourlyLimit.acquire("k", window_seconds: 60, now: now + 59)

      # Past it.
      assert :ok = HourlyLimit.acquire("k", window_seconds: 60, now: now + 61)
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

  describe "clear/0" do
    test "resets every window" do
      :ok = HourlyLimit.acquire("k")
      assert {:error, :rate_limited, _} = HourlyLimit.acquire("k")

      :ok = HourlyLimit.clear()
      assert :ok = HourlyLimit.acquire("k")
    end
  end
end
