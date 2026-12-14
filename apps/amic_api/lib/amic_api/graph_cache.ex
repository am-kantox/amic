defmodule AmicApi.GraphCache do
  @moduledoc """
  Hourly cache for publicly requested graphs.

  ## Why cache

  A graph request loads a neighbourhood from Postgres, ranks it, and serialises
  the result — expensive enough that serving it per-request would let one client
  pin the database. But the underlying data changes slowly: a person's
  subscriptions do not shift minute to minute.

  An hourly window is the right granularity: fresh enough that a new follow
  appears within the hour, cheap enough that a thousand requests cost one load.

  ## Why ETS

  Reads dominate writes and the payload is a plain map. ETS gives concurrent
  reads with no serialisation through a single process, which matters because
  the whole point is handling many requests.

  ## Single-flight

  Two simultaneous requests for a cold key would both load the graph. The cache
  serialises them through a `GenServer` call so the second waits for the first
  rather than duplicating the work — the same reason a stampede guard exists in
  any cache worth the name.

  ## Failure policy

  A failed load is **not** cached. Caching an error would turn a transient
  database blip into an hour of failed requests.
  """

  use GenServer

  @table :amic_graph_cache
  @default_ttl_seconds 3_600

  @doc "Start the cache."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Return the cached value for `key`, or compute and cache it.

  `fun` is called only on a miss. Returns `{:ok, value}` or `{:error, reason}`;
  errors are returned but not stored.
  """
  @spec fetch(term(), (-> {:ok, term()} | {:error, term()})) ::
          {:ok, term()} | {:error, term()}
  def fetch(key, fun) when is_function(fun, 0) do
    case lookup(key) do
      {:ok, value} ->
        {:ok, value}

      :miss ->
        # Serialise misses so two simultaneous requests do not both load.
        GenServer.call(__MODULE__, {:compute, key, fun}, 30_000)
    end
  end

  @doc """
  Look up a key without computing. Exposed for tests and diagnostics.
  """
  @spec lookup(term()) :: {:ok, term()} | :miss
  def lookup(key) do
    ensure_table()

    case :ets.lookup(@table, key) do
      [{^key, value, expires_at}] ->
        if System.monotonic_time(:second) < expires_at do
          {:ok, value}
        else
          :ets.delete(@table, key)
          :miss
        end

      [] ->
        :miss
    end
  end

  @doc """
  Clear the cache. Intended for tests.
  """
  @spec clear() :: :ok
  def clear do
    ensure_table()
    :ets.delete_all_objects(@table)
    :ok
  end

  @doc """
  The TTL in seconds. Exposed so a response can advertise a matching
  `Cache-Control` max-age.
  """
  @spec ttl_seconds() :: pos_integer()
  def ttl_seconds do
    Application.get_env(:amic_api, :graph_cache_ttl_seconds, @default_ttl_seconds)
  end

  defp store(key, value) do
    ensure_table()
    :ets.insert(@table, {key, value, System.monotonic_time(:second) + ttl_seconds()})
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined -> :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
      _ref -> @table
    end
  rescue
    ArgumentError -> @table
  end

  @impl true
  def init(_opts) do
    ensure_table()
    {:ok, %{}}
  end

  @impl true
  def handle_call({:compute, key, fun}, _from, state) do
    # Re-check: another caller may have filled it while we waited in the queue.
    case lookup(key) do
      {:ok, value} ->
        {:reply, {:ok, value}, state}

      :miss ->
        case fun.() do
          {:ok, value} = ok ->
            store(key, value)
            {:reply, ok, state}

          {:error, _} = error ->
            # Do not cache failures: a transient blip must not become an hour of
            # failed requests.
            {:reply, error, state}
        end
    end
  end
end
