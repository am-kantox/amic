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

  ETS, because the check happens on every request and must be cheap. State is
  per-node: in a multi-node deployment each node would admit one request, so a
  shared store is the upgrade path. That is called out rather than hidden.
  """

  use GenServer

  @table :amic_hourly_limit
  @default_window_seconds 3_600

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
      {:ok, expires_at} -> max(expires_at - now, 0)
      :miss -> 0
    end
  end

  @doc """
  Clear all windows. Intended for tests.
  """
  @spec clear() :: :ok
  def clear do
    ensure_table()
    :ets.delete_all_objects(@table)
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
        :ets.insert(@table, {key, now + window})
        {:reply, :ok, state}
    end
  end
end
