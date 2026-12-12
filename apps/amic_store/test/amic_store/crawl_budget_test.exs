defmodule AmicStore.CrawlBudgetTest do
  @moduledoc """
  Tests for the persistent per-host daily budget.

  The point of this table is that a crawl restart must not reset a host's
  allowance, so the tests focus on accumulation across calls.
  """
  use AmicStore.DataCase, async: false

  alias AmicStore.CrawlBudget

  @host "mastodon.example"

  setup do
    CrawlBudget.reset(@host)
    on_exit(fn -> CrawlBudget.reset(@host) end)
    :ok
  end

  describe "consume/2" do
    test "allows requests under the limit" do
      assert :ok = CrawlBudget.consume(@host, limit: 5)
      assert :ok = CrawlBudget.consume(@host, limit: 5)
    end

    test "counts requests" do
      CrawlBudget.consume(@host, limit: 10)
      CrawlBudget.consume(@host, limit: 10)
      assert CrawlBudget.used(@host) == 2
    end

    test "reports exhaustion once the limit is reached" do
      for _ <- 1..3, do: CrawlBudget.consume(@host, limit: 3)

      assert {:error, {:budget_exhausted, used, 3}} =
               CrawlBudget.consume(@host, limit: 3)

      assert used == 3
    end

    test "a refused request does not inflate the counter" do
      for _ <- 1..3, do: CrawlBudget.consume(@host, limit: 3)
      assert {:error, {:budget_exhausted, _, _}} = CrawlBudget.consume(@host, limit: 3)

      # The refused token is returned, so the count stays at the limit.
      assert CrawlBudget.used(@host) == 3
    end

    test "budgets accumulate across separate calls, as across crawl runs" do
      CrawlBudget.consume(@host, limit: 2)
      # A "new crawl run" is just another call: the count persists.
      CrawlBudget.consume(@host, limit: 2)

      assert {:error, {:budget_exhausted, _, _}} = CrawlBudget.consume(@host, limit: 2)
    end

    test "hosts have independent budgets" do
      CrawlBudget.consume(@host, limit: 1)
      assert {:error, {:budget_exhausted, _, _}} = CrawlBudget.consume(@host, limit: 1)

      assert :ok = CrawlBudget.consume("other.example", limit: 1)
      CrawlBudget.reset("other.example")
    end

    test "days have independent budgets" do
      today = ~D[2026-12-12]
      tomorrow = ~D[2026-12-13]

      CrawlBudget.consume(@host, limit: 1, day: today)

      assert {:error, {:budget_exhausted, _, _}} =
               CrawlBudget.consume(@host, limit: 1, day: today)

      assert :ok = CrawlBudget.consume(@host, limit: 1, day: tomorrow)
    end
  end

  describe "used/2" do
    test "returns 0 for an unseen host" do
      assert CrawlBudget.used("never.example") == 0
    end

    test "returns the count for a day" do
      CrawlBudget.consume(@host, limit: 10, day: ~D[2026-01-01])
      CrawlBudget.consume(@host, limit: 10, day: ~D[2026-01-01])

      assert CrawlBudget.used(@host, day: ~D[2026-01-01]) == 2
      assert CrawlBudget.used(@host, day: ~D[2026-01-02]) == 0
    end
  end

  describe "daily_limit/1" do
    test "returns the default when no override exists" do
      Application.put_env(:amic_crawl, :default_daily_limit, 42)
      on_exit(fn -> Application.delete_env(:amic_crawl, :default_daily_limit) end)

      assert CrawlBudget.daily_limit(@host) == 42
    end

    test "honours a per-host override" do
      Application.put_env(:amic_crawl, :host_daily_limits, %{@host => 7})
      on_exit(fn -> Application.delete_env(:amic_crawl, :host_daily_limits) end)

      assert CrawlBudget.daily_limit(@host) == 7
      assert CrawlBudget.daily_limit("other.example") == 500
    end

    test "returns the default when called with no host" do
      Application.put_env(:amic_crawl, :default_daily_limit, 99)
      on_exit(fn -> Application.delete_env(:amic_crawl, :default_daily_limit) end)

      assert CrawlBudget.daily_limit() == 99
    end
  end

  describe "reset/1" do
    test "clears a host's budget" do
      CrawlBudget.consume(@host, limit: 10)
      assert CrawlBudget.used(@host) == 1

      :ok = CrawlBudget.reset(@host)
      assert CrawlBudget.used(@host) == 0
    end
  end

  describe "failure policy" do
    test "today/0 is a UTC date" do
      assert CrawlBudget.today() == Date.utc_today()
    end
  end
end
