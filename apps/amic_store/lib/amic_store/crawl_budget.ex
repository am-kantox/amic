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
          :ok
          | {:error, {:budget_exhausted, non_neg_integer(), non_neg_integer()}}
          | {:error, {:budget_unavailable, term()}}
  def consume(host, opts \\ []) when is_binary(host) do
    # The per-host override must be resolved here, not inside the default: a
    # caller that passes no :limit still expects the host's own allowance.
    limit = Keyword.get_lazy(opts, :limit, fn -> daily_limit(host) end)
    day = Keyword.get_lazy(opts, :day, &today/0)

    if limit <= 0 do
      {:error, {:budget_exhausted, used(host, opts), limit}}
    else
      case atomic_consume(host, day, limit) do
        :ok ->
          :ok

        :exhausted ->
          {:error, {:budget_exhausted, used(host, opts), limit}}

        {:error, reason} ->
          # Fail closed: an outage must not become an unbounded crawl.
          {:error, {:budget_unavailable, reason}}
      end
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
  @spec daily_limit(String.t() | nil) :: non_neg_integer()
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

  @doc """
  The state of one host's budget.

  Returns a map with `:host`, `:used`, `:limit`, `:remaining`, `:exhausted` and
  `:fraction` (used/limit, clamped to `0.0..1.0`).

  Exposed so an operator can answer "how much of this host's allowance is left?"
  without querying Postgres by hand.
  """
  @spec status(String.t(), keyword()) :: %{
          host: String.t(),
          used: non_neg_integer(),
          limit: non_neg_integer(),
          remaining: non_neg_integer(),
          exhausted: boolean(),
          fraction: float()
        }
  def status(host, opts \\ []) when is_binary(host) do
    limit = Keyword.get_lazy(opts, :limit, fn -> daily_limit(host) end)
    used = used(host, opts)
    remaining = max(limit - used, 0)

    %{
      host: host,
      used: used,
      limit: limit,
      remaining: remaining,
      exhausted: used >= limit,
      fraction: if(limit > 0, do: min(used / limit, 1.0), else: 1.0)
    }
  end

  @doc """
  Budget state for every host that has spent anything today, worst first.

  ## Options

    * `:day` — the bucket to report (default today)
    * `:limit` — override the per-host limit for the report
  """
  @spec report(keyword()) :: [map()]
  def report(opts \\ []) do
    day = Keyword.get_lazy(opts, :day, &today/0)

    Enum.map(
      Repo.all(
        from(b in CrawlBudgetEntry,
          where: b.day == ^day,
          order_by: [desc: b.count],
          select: %{host: b.host, count: b.count}
        )
      ),
      fn %{host: host, count: count} ->
        limit = Keyword.get_lazy(opts, :limit, fn -> daily_limit(host) end)

        %{
          host: host,
          used: count,
          limit: limit,
          remaining: max(limit - count, 0),
          exhausted: count >= limit,
          fraction: if(limit > 0, do: min(count / limit, 1.0), else: 1.0)
        }
      end
    )
  end

  @doc """
  A human-readable one-line-per-host summary of today's budget usage.
  """
  @spec summary(keyword()) :: String.t()
  def summary(opts \\ []) do
    case report(opts) do
      [] ->
        "No crawl budget spent today."

      rows ->
        header = String.pad_trailing("host", 32) <> String.pad_trailing("used", 10) <> "limit"

        lines =
          Enum.map(rows, fn row ->
            status = if row.exhausted, do: "EXHAUSTED", else: ""

            String.pad_trailing(row.host, 32) <>
              String.pad_trailing("#{row.used}", 10) <>
              "#{row.limit} #{status}"
          end)

        Enum.join([header | lines], "\n")
    end
  end

  # Single-statement atomic conditional upsert: increments only when
  # `count < limit`, so concurrent callers can never race past the daily cap.
  defp atomic_consume(host, day, limit) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    sql = """
    INSERT INTO crawl_budgets (host, day, count, inserted_at, updated_at)
    VALUES ($1, $2, 1, $3, $3)
    ON CONFLICT (host, day) DO UPDATE
      SET count = crawl_budgets.count + 1,
          updated_at = $3
      WHERE crawl_budgets.count < $4
    RETURNING count
    """

    case Repo.query(sql, [host, day, now, limit]) do
      {:ok, %{num_rows: 1}} -> :ok
      {:ok, %{num_rows: 0}} -> :exhausted
      {:error, reason} -> {:error, reason}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:error, error}
  end
end
