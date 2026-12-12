defmodule AmicCrawl.RobotsCache do
  @moduledoc """
  Caches fetched `robots.txt` bodies per host.

  `robots.txt` changes rarely, but a crawl touches many URLs on the same host.
  Fetching it per URL would be both slow and impolite — the exact behaviour the
  file is asking us to avoid.

  ## Failure policy

  Failures are cached for a **shorter** TTL than successes. A host that is
  briefly down should be retried sooner than one whose `robots.txt` we already
  know, but not on every single request.
  """

  use GenServer

  @table :amic_robots_cache
  @default_ttl_seconds 3_600
  @default_failure_ttl_seconds 300

  @doc "Start the cache."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Return the cached `robots.txt` body for `host`, or fetch and cache it.

  `fetcher` receives the `robots.txt` URL and returns `{:ok, body}` or
  `{:error, reason}`.
  """
  @spec fetch(String.t(), (String.t() -> {:ok, String.t()} | {:error, term()})) ::
          {:ok, String.t()} | {:error, term()}
  def fetch(host, fetcher) when is_binary(host) and is_function(fetcher, 1) do
    case lookup(host) do
      {:ok, body} ->
        {:ok, body}

      {:error, reason} ->
        {:error, reason}

      :miss ->
        url = AmicCrawl.Robots.url_for(host)

        case fetcher.(url) do
          {:ok, body} when is_binary(body) ->
            store(host, {:ok, body}, success_ttl())
            {:ok, body}

          {:error, reason} ->
            store(host, {:error, reason}, failure_ttl())
            {:error, reason}

          other ->
            reason = {:unexpected_fetcher_result, other}
            store(host, {:error, reason}, failure_ttl())
            {:error, reason}
        end
    end
  end

  @doc "Look up a host without fetching."
  @spec lookup(String.t()) :: {:ok, String.t()} | {:error, term()} | :miss
  def lookup(host) do
    ensure_table()

    case :ets.lookup(@table, host) do
      [{^host, result, expires_at}] ->
        if System.monotonic_time(:second) < expires_at do
          result
        else
          :ets.delete(@table, host)
          :miss
        end

      [] ->
        :miss
    end
  end

  @doc "Clear the cache. Intended for tests."
  @spec clear() :: :ok
  def clear do
    ensure_table()
    :ets.delete_all_objects(@table)
    :ok
  end

  defp store(host, result, ttl) do
    ensure_table()
    :ets.insert(@table, {host, result, System.monotonic_time(:second) + ttl})
  end

  defp success_ttl do
    Application.get_env(:amic_crawl, :robots_ttl_seconds, @default_ttl_seconds)
  end

  defp failure_ttl do
    Application.get_env(:amic_crawl, :robots_failure_ttl_seconds, @default_failure_ttl_seconds)
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])

      _ref ->
        @table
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
