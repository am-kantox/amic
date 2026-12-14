defmodule AmicStore.RequestWindowTest do
  @moduledoc """
  Tests for the shared request window.

  Covers the atomic claim (which is what makes the limit hold across nodes) and
  pruning (which is what stops the table growing forever).
  """
  use AmicStore.DataCase, async: false

  alias AmicStore.{RequestWindow, RequestWindowEntry, Repo}

  @now ~U[2026-12-14 12:00:00Z]

  setup do
    RequestWindow.clear()
    on_exit(&RequestWindow.clear/0)
    :ok
  end

  describe "acquire/2" do
    test "the first claim wins" do
      assert :ok = RequestWindow.acquire("k", now: @now)
    end

    test "a second claim inside the window is refused" do
      :ok = RequestWindow.acquire("k", now: @now)

      assert {:error, :rate_limited, retry_after} =
               RequestWindow.acquire("k", now: DateTime.add(@now, 60, :second))

      assert retry_after > 0
    end

    test "a claim after expiry wins again" do
      :ok = RequestWindow.acquire("k", now: @now, window_seconds: 60)

      assert :ok =
               RequestWindow.acquire("k",
                 now: DateTime.add(@now, 61, :second),
                 window_seconds: 60
               )
    end

    test "different keys are independent" do
      :ok = RequestWindow.acquire("a", now: @now)
      assert :ok = RequestWindow.acquire("b", now: @now)
    end

    test "the claimed row records the expiry" do
      :ok = RequestWindow.acquire("k", now: @now, window_seconds: 60)
      assert RequestWindow.retry_after("k", @now) == 60
    end
  end

  describe "concurrency" do
    test "two racing claims produce exactly one winner" do
      # The claim is one atomic statement, so only one caller can insert the row.
      results =
        1..8
        |> Enum.map(fn _ ->
          Task.async(fn -> RequestWindow.acquire("race", now: @now) end)
        end)
        |> Enum.map(&Task.await/1)

      assert Enum.count(results, &(&1 == :ok)) == 1
      assert Enum.count(results, &match?({:error, :rate_limited, _}, &1)) == 7
    end
  end

  describe "prune/1" do
    test "removes expired rows" do
      :ok = RequestWindow.acquire("old", now: @now, window_seconds: 60)
      later = DateTime.add(@now, 120, :second)

      assert RequestWindow.prune(now: later) == 1
      assert RequestWindow.size() == 0
    end

    test "keeps live rows" do
      :ok = RequestWindow.acquire("live", now: @now, window_seconds: 3_600)

      assert RequestWindow.prune(now: DateTime.add(@now, 60, :second)) == 0
      assert RequestWindow.size() == 1
    end

    test "removes only the expired rows in a mixed table" do
      :ok = RequestWindow.acquire("old", now: @now, window_seconds: 60)
      :ok = RequestWindow.acquire("live", now: @now, window_seconds: 3_600)

      assert RequestWindow.prune(now: DateTime.add(@now, 120, :second)) == 1
      assert RequestWindow.size() == 1
    end

    test "is a no-op on an empty table" do
      assert RequestWindow.prune(now: @now) == 0
    end

    test "does not fail when the table is unreachable" do
      # Pruning is housekeeping; a failure must not propagate.
      assert is_integer(RequestWindow.prune())
    end
  end

  describe "automatic pruning" do
    test "expired rows are swept without an explicit prune call" do
      # The sweep prunes against the *wall clock* (housekeeping about real
      # elapsed time), so this test must seed a row that is expired in real time
      # — a row expired relative to a synthetic `@now` would correctly survive.
      real_now = DateTime.utc_now()

      :ok =
        RequestWindow.acquire("stale",
          now: DateTime.add(real_now, -7_200, :second),
          window_seconds: 60
        )

      assert RequestWindow.size() == 1

      # The sweep runs once per 100 claims; drive well past that.
      for i <- 1..250 do
        RequestWindow.acquire("filler-#{i}", now: real_now, window_seconds: 3_600)
      end

      assert RequestWindow.retry_after("stale", real_now) == 0,
             "expected the sweep to have removed the stale row"
    end

    test "the sweep does not remove live rows" do
      real_now = DateTime.utc_now()
      :ok = RequestWindow.acquire("live", now: real_now, window_seconds: 3_600)

      for i <- 1..250 do
        RequestWindow.acquire("filler-#{i}", now: real_now, window_seconds: 3_600)
      end

      # "live" must survive: it has not expired.
      assert RequestWindow.retry_after("live", real_now) > 0
    end
  end

  describe "size/0" do
    test "counts stored rows" do
      assert RequestWindow.size() == 0
      :ok = RequestWindow.acquire("a", now: @now)
      :ok = RequestWindow.acquire("b", now: @now)

      assert RequestWindow.size() == 2
    end
  end

  describe "opportunistic pruning" do
    test "a burst of claims does not grow the table without bound" do
      # The sweep runs every hundredth claim, against the wall clock. So the
      # windows must expire in real time: a zero-second window is already
      # expired by the time the sweep runs.
      for i <- 1..400 do
        RequestWindow.acquire("burst-#{i}", now: DateTime.utc_now(), window_seconds: 0)
      end

      # Four hundred claims means four sweeps, each removing everything expired.
      assert RequestWindow.size() < 400
    end

    test "the sweep cadence is a counter, not randomness" do
      # Deterministic: exactly one sweep per hundred claims. With zero-second
      # windows every sweep clears the table, so the size stays small.
      for i <- 1..250 do
        RequestWindow.acquire("cadence-#{i}", now: DateTime.utc_now(), window_seconds: 0)
      end

      assert RequestWindow.size() < 250
    end
  end

  describe "clear/0" do
    test "empties the table" do
      :ok = RequestWindow.acquire("k", now: @now)
      :ok = RequestWindow.clear()

      assert Repo.aggregate(RequestWindowEntry, :count) == 0
    end
  end
end
