defmodule AmicApi.KeyCache do
  @moduledoc """
  Caches public keys fetched from remote `keyId` URLs.

  Every inbound signed request names a `keyId` that points at a remote actor
  document. Fetching it on each request would hammer instances that never asked
  to be crawled — precisely the impoliteness Amic exists to avoid.

  ## Design

  An ETS table with a TTL. Successful fetches are cached; **failures are not**,
  so a transient network blip does not pin a bad answer for the whole TTL.

  ## Why ETS and not a GenServer

  Reads dominate writes, and the data is a simple map. ETS gives concurrent
  reads with no serialisation through a single process.

  ## Negative caching

  Deliberately absent. Caching "this key does not exist" would let an attacker
  poison the cache by racing a fetch before the legitimate key is published.
  """

  use GenServer

  @table :amic_key_cache
  @default_ttl_seconds 300
  @default_max_entries 10_000

  @doc "Start the cache."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Return the cached PEM for `key_id`, or fetch and cache it.

  `fetcher` is called only on a miss. Returns `{:ok, pem}` or `{:error, reason}`.
  """
  @spec fetch(String.t(), (String.t() -> {:ok, String.t()} | {:error, term()})) ::
          {:ok, String.t()} | {:error, term()}
  def fetch(key_id, fetcher) when is_binary(key_id) and is_function(fetcher, 1) do
    case lookup(key_id) do
      {:ok, pem} ->
        {:ok, pem}

      :miss ->
        case fetcher.(key_id) do
          {:ok, value} = ok when is_binary(value) or is_map(value) ->
            store(key_id, value)
            ok

          {:error, _} = error ->
            error

          other ->
            {:error, {:unexpected_fetcher_result, other}}
        end
    end
  end

  @doc """
  Look up a key without fetching. Exposed for tests and diagnostics.
  """
  @spec lookup(String.t()) :: {:ok, String.t()} | :miss
  def lookup(key_id) do
    ensure_table()

    case :ets.lookup(@table, key_id) do
      [{^key_id, pem, expires_at}] ->
        if System.monotonic_time(:second) < expires_at do
          {:ok, pem}
        else
          :ets.delete(@table, key_id)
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

  defp store(key_id, pem) do
    ensure_table()
    evict_if_full()
    ttl = Application.get_env(:amic_api, :key_cache_ttl_seconds, @default_ttl_seconds)
    expires_at = System.monotonic_time(:second) + ttl
    :ets.insert(@table, {key_id, pem, expires_at})
  end

  defp evict_if_full do
    max = Application.get_env(:amic_api, :key_cache_max_entries, @default_max_entries)

    if :ets.info(@table, :size) >= max do
      target = max - div(max, 10)

      victims =
        :ets.foldl(
          fn {k, _v, expires_at}, acc -> [{expires_at, k} | acc] end,
          [],
          @table
        )
        |> Enum.sort()
        |> Enum.take(max(:ets.info(@table, :size) - target, 1))

      Enum.each(victims, fn {_exp, k} -> :ets.delete(@table, k) end)
    end
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        # Public so any process can read; writes go through the same table.
        :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])

      _ref ->
        @table
    end
  rescue
    ArgumentError ->
      # Another process created it between the check and the call.
      @table
  end

  @impl true
  def init(opts) do
    ensure_table()
    _ = opts
    {:ok, %{}}
  end
end
