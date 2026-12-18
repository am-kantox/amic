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

  ## Per-host rates

  A host may declare a slower rate than the default — `robots.txt`'s
  `Crawl-delay` is the usual reason. `set_rate/3` overrides a single host
  without touching the others, and the override survives bucket resets for that
  host so a re-crawl does not silently forget what the host asked for.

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

  @doc """
  Set the request rate for one host, in requests per second.

  Used to apply `robots.txt`'s `Crawl-delay`: a delay of 5 seconds becomes a rate
  of 0.2 requests per second. The burst is reduced to one so a `Crawl-delay` host
  never receives a burst — a delay is a request for spacing, and a burst of three
  immediately after idle time would violate its spirit.

  A rate that is not slower than the current one is still applied, because the
  host may have changed its mind in either direction.
  """
  @spec set_rate(host(), float(), keyword()) :: :ok
  def set_rate(host, rate, opts \\ []) when is_number(rate) and rate > 0 do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:set_rate, host, rate})
  end

  @doc """
  The effective rate for a host, in requests per second.
  """
  @spec rate_for(host(), keyword()) :: float()
  def rate_for(host, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:rate_for, host})
  end

  @doc "Reset all buckets and per-host overrides. Intended for tests."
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
       host_rates: %{},
       rate: Keyword.get(opts, :rate, @default_rate),
       burst: Keyword.get(opts, :burst, @default_burst),
       clock: Keyword.get(opts, :clock, &now_ms/0)
     }}
  end

  @impl true
  def handle_call({:acquire, host}, _from, state) do
    now = state.clock.()
    rate = effective_rate(state, host)
    burst = effective_burst(state, host)

    bucket =
      state.buckets
      |> Map.get(host, new_bucket(burst, now))
      |> refill(now, rate, burst)

    if bucket.tokens >= 1.0 do
      bucket = %{bucket | tokens: bucket.tokens - 1.0}
      {:reply, :ok, put_in(state.buckets[host], bucket)}
    else
      deficit = 1.0 - bucket.tokens
      retry_after = ceil(deficit / rate * 1000)
      {:reply, {:error, :rate_limited, retry_after}, put_in(state.buckets[host], bucket)}
    end
  end

  def handle_call({:set_rate, host, rate}, _from, state) do
    old_rate = Map.get(state.host_rates, host)
    state = put_in(state.host_rates[host], rate)

    # Never delete an existing bucket when the rate is unchanged (calling
    # `set_rate` on every URL check for a Crawl-delay host would otherwise
    # reset an exhausted bucket back to 1.0 tokens and disable rate limiting).
    # When the rate changes, cap remaining tokens to the new burst (1.0) so a
    # slower rate takes effect immediately without granting free tokens.
    buckets =
      if old_rate == rate do
        state.buckets
      else
        case Map.get(state.buckets, host) do
          nil -> state.buckets
          bucket -> Map.put(state.buckets, host, %{bucket | tokens: min(bucket.tokens, 1.0)})
        end
      end

    {:reply, :ok, %{state | buckets: buckets}}
  end

  def handle_call({:rate_for, host}, _from, state) do
    {:reply, effective_rate(state, host), state}
  end

  def handle_call(:reset, _from, state) do
    {:reply, :ok, %{state | buckets: %{}, host_rates: %{}}}
  end

  defp effective_rate(state, host), do: Map.get(state.host_rates, host, state.rate)

  # A host with a declared rate gets a burst of one: a delay is a request for
  # spacing, and a burst would violate its spirit.
  defp effective_burst(state, host) do
    if Map.has_key?(state.host_rates, host), do: 1, else: state.burst
  end

  defp new_bucket(burst, now) do
    %{tokens: burst * 1.0, updated_at: now}
  end

  defp refill(bucket, now, rate, burst) do
    elapsed_s = max(now - bucket.updated_at, 0) / 1000
    tokens = min(burst * 1.0, bucket.tokens + elapsed_s * rate)
    %{bucket | tokens: tokens, updated_at: now}
  end

  defp now_ms, do: System.monotonic_time(:millisecond)
end
