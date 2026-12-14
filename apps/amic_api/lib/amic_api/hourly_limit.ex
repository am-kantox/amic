defmodule AmicApi.HourlyLimit do
  @moduledoc """
  Once-per-hour gate for external graph requests.

  ## Why a separate limiter

  `AmicCrawl.RateLimiter` protects *other people's servers* — it is about being a
  good citizen when crawling. This protects *our own database* from external
  callers asking for the same graph over and over. Different concern, different
  window, so a different module.

  ## Policy

  One request per key per hour. A request that arrives inside the window is
  **rejected** with the time remaining, not queued: a caller who asks twice in a
  minute wants an answer now, and telling them "come back in 47 minutes" is more
  useful than silently deferring.

  The rejection carries `retry_after` in seconds, so a client can back off
  correctly rather than guessing.

  ## Window semantics

  Fixed window from the *first* request in each period, not a sliding window. A
  sliding window would let a caller who waits 59 minutes get two answers a
  minute apart, which defeats the purpose.

  ## Storage

  Two tiers, because they answer different questions:

    * **ETS** — the fast path. A single node's own recent claims are answered
      without touching the database.
    * **Postgres** (`AmicStore.RequestWindow`) — the authoritative path. ETS is
      per-node, so in a multi-node deployment each node would admit one request
      and the effective limit would multiply by the node count. The table makes
      the window genuinely shared.

  The database is consulted only when ETS does not already know the answer is
  "no", so the common rejection is free and the common admission costs one
  statement.

  ## Failure policy

  If the database is unavailable, `acquire/2` **fails open**: it admits the
  request. Refusing every request during a blip is worse than briefly exceeding a
  politeness budget that exists to protect our own capacity. The alternative —
  failing closed — turns a database hiccup into a total outage.
  """

  use GenServer

  require Logger

  @table :amic_hourly_limit
  @default_window_seconds 3_600
  @default_max_entries 50_000

  @doc "Start the limiter."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Try to claim the current window for `key`.

  Returns `:ok` when the request may proceed, or
  `{:error, :rate_limited, retry_after_seconds}` when it may not.
  """
  @spec acquire(String.t(), keyword()) :: :ok | {:error, :rate_limited, non_neg_integer()}
  def acquire(key, opts \\ []) when is_binary(key) do
    window = Keyword.get(opts, :window_seconds, window_seconds())
    now = Keyword.get_lazy(opts, :now, &now_seconds/0)

    case local_acquire(key, window, now) do
      :ok ->
        case shared_acquire(key, window, opts) do
          :ok ->
            :ok

          {:error, :rate_limited, retry_after} = limited ->
            # Align local ETS expiry with the authoritative shared window so
            # this node does not reject longer than the remaining shared TTL.
            ensure_table()
            :ets.insert(@table, {key, now + retry_after})
            limited
        end

      {:error, :rate_limited, _} = limited ->
        limited
    end
  end

  # The shared check. `now` is a monotonic second locally but a wall clock in the
  # database, so the two are kept separate.
  defp shared_acquire(key, window, opts) do
    now = Keyword.get_lazy(opts, :wall_now, &DateTime.utc_now/0)

    case AmicStore.RequestWindow.acquire(key, window_seconds: window, now: now) do
      :ok ->
        :ok

      {:error, :rate_limited, retry_after} ->
        {:error, :rate_limited, retry_after}

      {:error, :unavailable} ->
        # Fail open: a database blip must not become a total outage.
        Logger.warning("amic: shared window unavailable for #{key}; admitting request")
        :ok
    end
  end

  defp local_acquire(key, window, now) do
    GenServer.call(__MODULE__, {:acquire, key, window, now}, 5_000)
  end

  @doc """
  When `key` may next be requested, as seconds from now.

  Returns `0` when it may be requested immediately.
  """
  @spec retry_after(String.t(), keyword()) :: non_neg_integer()
  def retry_after(key, opts \\ []) when is_binary(key) do
    # The stored expiry already encodes the window, so only `now` matters here.
    now = Keyword.get_lazy(opts, :now, &now_seconds/0)

    case lookup(key) do
      {:ok, expires_at} ->
        max(expires_at - now, 0)

      :miss ->
        # Not held locally; ask the shared store, which knows about other nodes.
        wall_now = Keyword.get_lazy(opts, :wall_now, &DateTime.utc_now/0)
        AmicStore.RequestWindow.retry_after(key, wall_now)
    end
  end

  @doc """
  Clear all windows, local and shared. Intended for tests and operator
  intervention.
  """
  @spec clear() :: :ok
  def clear do
    ensure_table()
    :ets.delete_all_objects(@table)
    # Both tiers must go, or the next request is still refused by the one left
    # behind.
    AmicStore.RequestWindow.clear()
    :ok
  end

  @doc """
  The configured window in seconds.
  """
  @spec window_seconds() :: pos_integer()
  def window_seconds do
    Application.get_env(:amic_api, :graph_request_window_seconds, @default_window_seconds)
  end

  defp lookup(key) do
    ensure_table()

    case :ets.lookup(@table, key) do
      [{^key, expires_at}] -> {:ok, expires_at}
      [] -> :miss
    end
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined -> :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
      _ref -> @table
    end
  rescue
    ArgumentError -> @table
  end

  defp now_seconds, do: System.monotonic_time(:second)

  @impl true
  def init(_opts) do
    ensure_table()
    {:ok, %{}}
  end

  @impl true
  def handle_call({:acquire, key, window, now}, _from, state) do
    case lookup(key) do
      {:ok, expires_at} when expires_at > now ->
        {:reply, {:error, :rate_limited, expires_at - now}, state}

      _expired_or_missing ->
        ensure_table()
        evict_if_full(now)
        :ets.insert(@table, {key, now + window})
        {:reply, :ok, state}
    end
  end

  defp evict_if_full(now) do
    max = Application.get_env(:amic_api, :hourly_limit_max_entries, @default_max_entries)

    if :ets.info(@table, :size) >= max do
      expired =
        :ets.foldl(
          fn {k, expires_at}, acc -> if expires_at <= now, do: [k | acc], else: acc end,
          [],
          @table
        )

      Enum.each(expired, &:ets.delete(@table, &1))

      if :ets.info(@table, :size) >= max do
        target = max - div(max, 10)

        victims =
          :ets.foldl(fn {k, exp}, acc -> [{exp, k} | acc] end, [], @table)
          |> Enum.sort()
          |> Enum.take(max(:ets.info(@table, :size) - target, 1))

        Enum.each(victims, fn {_exp, k} -> :ets.delete(@table, k) end)
      end
    end
  end
end
