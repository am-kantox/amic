defmodule AmicApi.HourlyLimitTest do
  @moduledoc """
  Tests for the once-per-hour gate on public graph requests.

  The boundary cases matter: a caller exactly at the hour mark must be admitted,
  and one a second before must not. An off-by-one here either blocks a legitimate
  request or lets the limit be bypassed.
  """
  use ExUnit.Case, async: false

  alias AmicApi.HourlyLimit

  @key "https://a.example/alice"
  @hour 3_600

  setup do
    # The limiter is already running under the application supervisor; starting
    # another would collide on the registered name.
    HourlyLimit.clear()
    on_exit(&HourlyLimit.clear/0)
    :ok
  end

  describe "acquire/2" do
    test "admits the first request" do
      assert :ok = HourlyLimit.acquire(@key, now: 0, window_seconds: @hour)
    end

    test "rejects an immediate second request" do
      :ok = HourlyLimit.acquire(@key, now: 0, window_seconds: @hour)

      assert {:error, :rate_limited, retry_after} =
               HourlyLimit.acquire(@key, now: 1, window_seconds: @hour)

      assert retry_after == @hour - 1
    end

    test "admits a request exactly at the hour boundary" do
      :ok = HourlyLimit.acquire(@key, now: 0, window_seconds: @hour)

      # At exactly 3600 the window has expired.
      assert :ok = HourlyLimit.acquire(@key, now: @hour, window_seconds: @hour)
    end

    test "rejects a request one second before the boundary" do
      :ok = HourlyLimit.acquire(@key, now: 0, window_seconds: @hour)

      assert {:error, :rate_limited, 1} =
               HourlyLimit.acquire(@key, now: @hour - 1, window_seconds: @hour)
    end

    test "different keys are limited independently" do
      :ok = HourlyLimit.acquire("https://a.example/alice", now: 0, window_seconds: @hour)
      assert :ok = HourlyLimit.acquire("https://b.example/bob", now: 0, window_seconds: @hour)
    end

    test "a rejected request does not extend the window" do
      :ok = HourlyLimit.acquire(@key, now: 0, window_seconds: @hour)

      # Hammering inside the window must not push the expiry further out.
      for t <- [10, 20, 30] do
        assert {:error, :rate_limited, _} =
                 HourlyLimit.acquire(@key, now: t, window_seconds: @hour)
      end

      assert :ok = HourlyLimit.acquire(@key, now: @hour, window_seconds: @hour)
    end

    test "the window is fixed, not sliding" do
      :ok = HourlyLimit.acquire(@key, now: 0, window_seconds: @hour)

      # A caller who waits 59 minutes gets one answer, then must wait again —
      # a sliding window would let them get two answers a minute apart.
      assert :ok = HourlyLimit.acquire(@key, now: @hour, window_seconds: @hour)

      assert {:error, :rate_limited, _} =
               HourlyLimit.acquire(@key, now: @hour + 60, window_seconds: @hour)
    end

    test "honours a custom window" do
      :ok = HourlyLimit.acquire(@key, now: 0, window_seconds: 10)

      assert {:error, :rate_limited, _} =
               HourlyLimit.acquire(@key, now: 5, window_seconds: 10)

      assert :ok = HourlyLimit.acquire(@key, now: 10, window_seconds: 10)
    end
  end

  describe "retry_after/2" do
    test "returns 0 for an unseen key" do
      assert HourlyLimit.retry_after("https://nope.example/x", now: 0) == 0
    end

    test "returns the remaining seconds" do
      :ok = HourlyLimit.acquire(@key, now: 0, window_seconds: @hour)
      assert HourlyLimit.retry_after(@key, now: 100) == @hour - 100
    end

    test "returns 0 once the window has expired" do
      :ok = HourlyLimit.acquire(@key, now: 0, window_seconds: @hour)
      assert HourlyLimit.retry_after(@key, now: @hour) == 0
    end
  end

  describe "clear/0" do
    test "resets every window" do
      :ok = HourlyLimit.acquire(@key, now: 0, window_seconds: @hour)
      :ok = HourlyLimit.clear()

      assert :ok = HourlyLimit.acquire(@key, now: 1, window_seconds: @hour)
    end
  end

  describe "window_seconds/0" do
    test "defaults to an hour" do
      assert HourlyLimit.window_seconds() == 3_600
    end

    test "can be configured" do
      Application.put_env(:amic_api, :graph_request_window_seconds, 60)
      on_exit(fn -> Application.delete_env(:amic_api, :graph_request_window_seconds) end)

      assert HourlyLimit.window_seconds() == 60
    end
  end
end
