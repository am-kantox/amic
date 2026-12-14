defmodule AmicApi.GraphCache do
  @moduledoc """
  Hourly cache for externally requested user graphs.

  An outside client asking for someone's graph triggers a neighbourhood load and
  a walk. Both are cheap individually, but an unauthenticated endpoint that
  rebuilds them per request is a denial-of-service vector: one caller in a loop
  costs the server a graph load per iteration.

  This cache makes the cost amortise. The first request for a graph computes it;
  every request within the window gets the same answer for free.

  ## Why an hour

  A graph changes slowly — follows are not high-frequency events, and a
  suggestion that is an hour stale is indistinguishable from a fresh one. An hour
  also bounds staleness to something a user would not notice, while making the
  cache genuinely effective: a hundred requests cost one computation.

  ## What is cached

  The *rendered* result, not the graph. Caching the graph would keep a large
  structure alive per actor; caching the answer keeps the entry small and makes
  eviction cheap.

  ## Failure policy

  A failed computation is **not** cached. Caching an error would pin a transient
  database blip for an hour, which is worse than recomputing.

  ## Size bound

  The table is capped. An unauthenticated endpoint that grows a cache without
  limit is a memory-exhaustion vector: a caller requesting a million distinct
  actors would fill the table. When the cap is reached the **oldest entries are
  evicted** rather than the write being refused, because refusing would turn a
  full cache into a hard failure for the caller who happened to arrive last.
  """

  use GenServer

  @table :amic_graph_cache
  @default_ttl_seconds 3_600
  @default_max_entries 10_000

  @doc "Start the cache."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Return the cached value for `key`, or compute and cache it.

  `fun` is called only on a miss. Returns whatever `fun` returns, so callers keep
  their own `{:ok, _}` / `{:error, _}` contract.
  """
  @spec fetch(term(), (-> result)) :: result when result: var
  def fetch(key, fun) when is_function(fun, 0) do
    case lookup(key) do
      {:ok, value} ->
        value

      :miss ->
        case fun.() do
          {:ok, _} = ok ->
            store(key, ok)
            ok

          {:error, _} = error ->
            # Never cache a failure: it would pin a transient blip for the whole
            # window.
            error

          other ->
            other
        end
    end
  end

  @doc """
  Look up a key without computing. Returns `{:ok, value}` or `:miss`.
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
  When the entry for `key` expires, as a Unix timestamp, or `nil` if absent.

  Exposed so the API can send an honest `Cache-Control: max-age`.
  """
  @spec expires_at(term()) :: non_neg_integer() | nil
  def expires_at(key) do
    ensure_table()

    case :ets.lookup(@table, key) do
      [{^key, _value, expires_at}] -> expires_at
      [] -> nil
    end
  end

  @doc "Clear the cache. Intended for tests."
  @spec clear() :: :ok
  def clear do
    ensure_table()
    :ets.delete_all_objects(@table)
    :ok
  end

  @doc """
  Drop every cached entry whose key or cached value mentions `actor_id`.

  Used when an actor opts out: an hour-old suggestion list or graph payload for
  *another* user that still names this actor would violate FEP-7e9f's opt-out
  guarantee, so both keys and cached payloads are checked.
  """
  @spec invalidate_actor(String.t()) :: :ok
  def invalidate_actor(actor_id) when is_binary(actor_id) do
    ensure_table()

    keys =
      :ets.foldl(
        fn {key, value, _expires}, acc ->
          if mentions?(key, actor_id) or mentions?(value, actor_id), do: [key | acc], else: acc
        end,
        [],
        @table
      )

    Enum.each(keys, &:ets.delete(@table, &1))
    :ok
  end

  defp mentions?(value, actor_id) when is_binary(value), do: value == actor_id

  defp mentions?(key, actor_id) when is_tuple(key) do
    key |> Tuple.to_list() |> Enum.any?(&mentions?(&1, actor_id))
  end

  defp mentions?(list, actor_id) when is_list(list) do
    Enum.any?(list, &mentions?(&1, actor_id))
  end

  defp mentions?(%AmicCore.Suggestion{person_of_interest: poi, items: items}, actor_id) do
    poi == actor_id or Enum.any?(items, &(&1.actor == actor_id))
  end

  defp mentions?(map, actor_id) when is_map(map) do
    Enum.any?(map, fn {_k, v} -> mentions?(v, actor_id) end)
  end

  defp mentions?(_value, _actor_id), do: false

  @doc "The configured TTL in seconds."
  @spec ttl_seconds() :: pos_integer()
  def ttl_seconds do
    Application.get_env(:amic_api, :graph_cache_ttl_seconds, @default_ttl_seconds)
  end

  defp store(key, value) do
    ensure_table()
    evict_if_full()
    :ets.insert(@table, {key, value, System.monotonic_time(:second) + ttl_seconds()})
  end

  # Evict the oldest entries when the table is at its cap.
  #
  # `:ets.info(:size)` is O(1), so the common case costs nothing. Eviction
  # removes a batch rather than one entry, so a full cache does not pay the
  # cost on every subsequent write.
  defp evict_if_full do
    max = max_entries()

    if :ets.info(@table, :size) >= max do
      evict_oldest(max - div(max, 10))
    end
  end

  defp evict_oldest(target) do
    # Expiry is monotonic-second based, so the smallest expiry is the oldest
    # write. Sorting the whole table would be O(n log n) per write; taking a
    # bounded sample and dropping its oldest is O(n) and good enough, since the
    # cap is a safety valve rather than an eviction policy to optimise.
    victims =
      :ets.foldl(
        fn {key, _value, expires_at}, acc -> [{expires_at, key} | acc] end,
        [],
        @table
      )
      |> Enum.sort()
      |> Enum.take(max(:ets.info(@table, :size) - target, 1))

    Enum.each(victims, fn {_expires, key} -> :ets.delete(@table, key) end)
  end

  @doc "The configured maximum number of entries."
  @spec max_entries() :: pos_integer()
  def max_entries do
    Application.get_env(:amic_api, :graph_cache_max_entries, @default_max_entries)
  end

  @doc "Current number of cached entries."
  @spec size() :: non_neg_integer()
  def size do
    ensure_table()
    :ets.info(@table, :size)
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
end
