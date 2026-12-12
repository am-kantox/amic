defmodule AmicStore.CrawlBudget do
  @moduledoc """
  Per-host request budgets that persist across crawl runs.

  The in-memory `AmicCrawl.Frontier` caps requests within a single crawl. That
  is not enough: a scheduled crawl that restarts every hour would reset its
  budget every hour and could hammer one host indefinitely.

  This table records requests per host per day, so a host's allowance is spent
  once and stays spent.

  ## Why a day bucket

  A rolling window needs per-request rows and a query per check. A daily bucket
  is coarse but sufficient: the goal is "do not exceed N requests to this host
  today", not precise rate shaping — that is the rate limiter's job.

  ## Failure policy

  If the budget check itself fails (database down), the caller should **deny**.
  Failing open would turn a transient outage into an unbounded crawl.
  """

  import Ecto.Query

  alias AmicStore.{CrawlBudgetEntry, Repo}

  @default_daily_limit 500

  @doc """
  Consume one request from `host`'s daily budget.

  Returns `:ok` when the request may proceed, or
  `{:error, {:budget_exhausted, used, limit}}`.
  """
  @spec consume(String.t(), keyword()) ::
          :ok | {:error, {:budget_exhausted, non_neg_integer(), non_neg_integer()}}
  def consume(host, opts \\ []) when is_binary(host) do
    # The per-host override must be resolved here, not inside the default: a
    # caller that passes no :limit still expects the host's own allowance.
    limit = Keyword.get_lazy(opts, :limit, fn -> daily_limit(host) end)
    day = Keyword.get_lazy(opts, :day, &today/0)

    case increment(host, day) do
      {:ok, used} when used <= limit ->
        :ok

      {:ok, used} ->
        # Over budget: give the token back so repeated checks do not inflate the
        # counter without bound.
        decrement(host, day)
        {:error, {:budget_exhausted, used - 1, limit}}

      {:error, reason} ->
        # Fail closed: an outage must not become an unbounded crawl.
        {:error, {:budget_unavailable, reason}}
    end
  end

  @doc """
  How many requests have been made to `host` today.
  """
  @spec used(String.t(), keyword()) :: non_neg_integer()
  def used(host, opts \\ []) do
    day = Keyword.get_lazy(opts, :day, &today/0)

    Repo.one(
      from(b in CrawlBudgetEntry,
        where: b.host == ^host and b.day == ^day,
        select: b.count
      )
    ) || 0
  end

  @doc """
  The daily limit for a host. Hosts may have individual overrides.
  """
  @spec daily_limit(String.t()) :: non_neg_integer()
  def daily_limit(host \\ nil) do
    overrides = Application.get_env(:amic_crawl, :host_daily_limits, %{})
    default = Application.get_env(:amic_crawl, :default_daily_limit, @default_daily_limit)

    case host && Map.get(overrides, host) do
      nil -> default
      limit -> limit
    end
  end

  @doc """
  Reset a host's budget. Intended for tests and operator intervention.
  """
  @spec reset(String.t()) :: :ok
  def reset(host) do
    Repo.delete_all(from(b in CrawlBudgetEntry, where: b.host == ^host))
    :ok
  end

  @doc "Today's bucket key, UTC."
  @spec today() :: Date.t()
  def today, do: Date.utc_today()

  defp increment(host, day) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.insert(
      %CrawlBudgetEntry{host: host, day: day, count: 1, inserted_at: now, updated_at: now},
      on_conflict: [inc: [count: 1], set: [updated_at: now]],
      conflict_target: [:host, :day],
      returning: [:count]
    )
    |> case do
      {:ok, %CrawlBudgetEntry{count: count}} -> {:ok, count}
      {:error, reason} -> {:error, reason}
    end
  end

  defp decrement(host, day) do
    Repo.update_all(
      from(b in CrawlBudgetEntry, where: b.host == ^host and b.day == ^day and b.count > 0),
      inc: [count: -1]
    )

    :ok
  end
end
