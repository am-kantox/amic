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
  Drop every cached entry whose key mentions `actor_id`.

  Used when an actor opts out: an hour-old suggestion list that still names them
  would violate the promise the opt-out makes. Invalidation is by key inspection
  rather than by tracking dependencies, because the key already contains the
  actor and the alternative is a reverse index that can drift.
  """
  @spec invalidate_actor(String.t()) :: :ok
  def invalidate_actor(actor_id) when is_binary(actor_id) do
    ensure_table()

    keys =
      :ets.foldl(
        fn {key, _value, _expires}, acc ->
          if mentions?(key, actor_id), do: [key | acc], else: acc
        end,
        [],
        @table
      )

    Enum.each(keys, &:ets.delete(@table, &1))
    :ok
  end

  defp mentions?(key, actor_id) when is_tuple(key) do
    key |> Tuple.to_list() |> Enum.any?(&mentions?(&1, actor_id))
  end

  defp mentions?(key, actor_id) when is_list(key) do
    Enum.any?(key, &mentions?(&1, actor_id))
  end

  defp mentions?(value, actor_id) when is_binary(value), do: value == actor_id
  defp mentions?(_value, _actor_id), do: false

  @doc "The configured TTL in seconds."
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
end
