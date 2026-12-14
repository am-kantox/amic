defmodule AmicCrawl.Frontier do
  @moduledoc """
  Depth-bounded BFS crawl frontier.

  Pure data structure — no I/O, no processes. The Oban worker drives it, which
  keeps the traversal logic testable without a database or a network.

  ## Budgets

  Every budget is a hard stop, not a suggestion:

    * `:max_actors` — total actors to visit
    * `:max_depth` — hops from the seed
    * `:max_requests_per_host` — per-host request ceiling

  When a budget is exhausted the frontier reports `:exhausted` rather than
  silently truncating, so the caller can log why the crawl stopped short.
  """

  @type t :: %__MODULE__{
          queue: :queue.queue({String.t(), non_neg_integer()}),
          visited: MapSet.t(String.t()),
          popped: non_neg_integer(),
          host_counts: %{String.t() => non_neg_integer()},
          opts: keyword()
        }

  defstruct queue: :queue.new(),
            visited: MapSet.new(),
            popped: 0,
            host_counts: %{},
            opts: []

  @doc """
  Create a frontier seeded with one actor URL.

  ## Options

    * `:max_depth` — default `2`
    * `:max_actors` — default `500`
    * `:max_requests_per_host` — default `100`
  """
  @spec new(String.t(), keyword()) :: t()
  def new(seed_url, opts \\ []) do
    %__MODULE__{
      queue: :queue.in({seed_url, 0}, :queue.new()),
      visited: MapSet.new([seed_url]),
      host_counts: %{},
      opts: [
        max_depth: Keyword.get(opts, :max_depth, 2),
        max_actors: Keyword.get(opts, :max_actors, 500),
        max_requests_per_host: Keyword.get(opts, :max_requests_per_host, 100)
      ]
    }
  end

  @doc """
  Pop the next URL to fetch.

  Returns `{:ok, url, depth, frontier}` or `:exhausted`.

  URLs on hosts that have hit their request ceiling are skipped, not consumed —
  they stay queued so a later, less busy pass can pick them up.
  """
  @spec pop(t()) :: {:ok, String.t(), non_neg_integer(), t()} | :exhausted
  def pop(%__MODULE__{} = f) do
    if f.popped >= f.opts[:max_actors] do
      :exhausted
    else
      do_pop(f, :queue.len(f.queue))
    end
  end

  defp do_pop(_f, 0), do: :exhausted

  defp do_pop(f, remaining) do
    case :queue.out(f.queue) do
      {{:value, {url, depth}}, rest} ->
        host = host_of(url)

        if Map.get(f.host_counts, host, 0) >= f.opts[:max_requests_per_host] do
          # Put it back at the tail and try the next entry.
          do_pop(%{f | queue: :queue.in({url, depth}, rest)}, remaining - 1)
        else
          f = %{
            f
            | queue: rest,
              popped: f.popped + 1,
              host_counts: Map.update(f.host_counts, host, 1, &(&1 + 1))
          }

          {:ok, url, depth, f}
        end

      {:empty, _} ->
        :exhausted
    end
  end

  @doc """
  Enqueue discovered URLs at `depth + 1`.

  URLs already visited are ignored, as are URLs beyond `:max_depth`.
  """
  @spec push(t(), [String.t()], non_neg_integer()) :: t()
  def push(%__MODULE__{} = f, urls, depth) do
    push_at(f, urls, depth + 1)
  end

  @doc """
  Enqueue URLs at an exact `target_depth` (used when resuming deferred URLs).
  """
  @spec push_at(t(), [String.t()], non_neg_integer()) :: t()
  def push_at(%__MODULE__{} = f, urls, target_depth) do
    if target_depth > f.opts[:max_depth] do
      f
    else
      Enum.reduce(urls, f, fn url, acc ->
        if is_binary(url) and not MapSet.member?(acc.visited, url) do
          %{
            acc
            | queue: :queue.in({url, target_depth}, acc.queue),
              visited: MapSet.put(acc.visited, url)
          }
        else
          acc
        end
      end)
    end
  end

  @doc "Number of URLs visited (including the seed)."
  @spec visited_count(t()) :: non_neg_integer()
  def visited_count(%__MODULE__{visited: visited}), do: MapSet.size(visited)

  @doc "Per-host request counts so far."
  @spec host_counts(t()) :: %{String.t() => non_neg_integer()}
  def host_counts(%__MODULE__{host_counts: counts}), do: counts

  @doc "Extract the host from a URL, or `\"unknown\"` if unparseable."
  @spec host_of(String.t()) :: String.t()
  def host_of(url) do
    case URI.parse(url) do
      %URI{host: nil} -> "unknown"
      %URI{host: host} -> host
    end
  end
end
