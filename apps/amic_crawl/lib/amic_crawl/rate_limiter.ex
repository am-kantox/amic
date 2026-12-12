defmodule AmicCrawl.RateLimiter do
  @moduledoc """
  Per-host token bucket.

  This is the component that makes Amic a good citizen rather than a scraper,
  and it is the main reason Elixir is the right language for this project: one
  process per host, supervised, is about thirty lines.

  ## Design

  A single `GenServer` holds a map of `host => bucket`. `acquire/2` is
  synchronous: it returns `:ok` when a token is available and `{:error,
  :rate_limited, retry_after_ms}` otherwise. Callers do not block, which keeps
  the Oban worker free to be rescheduled rather than parked.

  Buckets refill continuously (token bucket, not fixed window), so a burst after
  idle time is allowed but sustained hammering is not.

  ## Defaults

  One request per second per host with a burst of three. These are deliberately
  conservative; raise them per host only when an instance's `robots.txt` or
  documented limits allow it.
  """

  use GenServer

  @default_rate 1.0
  @default_burst 3

  @type host :: String.t()

  @doc "Start the limiter."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Try to take one token for `host`.

  Returns `:ok` or `{:error, :rate_limited, retry_after_ms}`.
  """
  @spec acquire(host(), keyword()) :: :ok | {:error, :rate_limited, non_neg_integer()}
  def acquire(host, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:acquire, host}, 5_000)
  end

  @doc "Reset all buckets. Intended for tests."
  @spec reset(keyword()) :: :ok
  def reset(opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, :reset)
  end

  @impl true
  def init(opts) do
    {:ok,
     %{
       buckets: %{},
       rate: Keyword.get(opts, :rate, @default_rate),
       burst: Keyword.get(opts, :burst, @default_burst),
       clock: Keyword.get(opts, :clock, &now_ms/0)
     }}
  end

  @impl true
  def handle_call({:acquire, host}, _from, state) do
    now = state.clock.()
    bucket = Map.get(state.buckets, host, new_bucket(state, now))
    bucket = refill(bucket, now, state)

    if bucket.tokens >= 1.0 do
      bucket = %{bucket | tokens: bucket.tokens - 1.0}
      {:reply, :ok, put_in(state.buckets[host], bucket)}
    else
      deficit = 1.0 - bucket.tokens
      retry_after = ceil(deficit / state.rate * 1000)
      {:reply, {:error, :rate_limited, retry_after}, put_in(state.buckets[host], bucket)}
    end
  end

  def handle_call(:reset, _from, state) do
    {:reply, :ok, %{state | buckets: %{}}}
  end

  defp new_bucket(state, now) do
    %{tokens: state.burst * 1.0, updated_at: now}
  end

  defp refill(bucket, now, state) do
    elapsed_s = max(now - bucket.updated_at, 0) / 1000
    tokens = min(state.burst * 1.0, bucket.tokens + elapsed_s * state.rate)
    %{bucket | tokens: tokens, updated_at: now}
  end

  defp now_ms, do: System.monotonic_time(:millisecond)
end
