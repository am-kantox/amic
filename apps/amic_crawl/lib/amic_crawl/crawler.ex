defmodule AmicCrawl.Crawler do
  @moduledoc """
  Depth-bounded following-graph crawler.

  Walks out from a seed actor, fetching each actor document and their
  `following` collection, persisting actors and follow edges as it goes.

  ## Politeness

  Every request goes through `AmicCrawl.RateLimiter`. When a host is rate
  limited the crawler does **not** sleep — it records the URL and stops the
  pass, so the caller can reschedule. Blocking a worker on a slow instance
  would starve every other instance.

  ## Testability

  Both collaborators are injected:

    * `:client` — a module implementing `fetch_actor/2` and `fetch_collection/2`
    * `:store` — a module implementing the `AmicCrawl.Store` behaviour

  Tests pass fakes, so traversal, budget, and politeness logic is exercised
  without a network or a database.
  """

  alias AmicActivitypub.Client
  alias AmicCrawl.{Frontier, RateLimiter}

  require Logger

  @type result :: %{
          actors: non_neg_integer(),
          follows: non_neg_integer(),
          deferred: [String.t()],
          stopped: :complete | :exhausted | :rate_limited
        }

  @doc """
  Crawl from `seed_url`.

  ## Options

    * `:client` — fetching module (default `AmicActivitypub.Client`)
    * `:store` — persistence module (default `AmicCrawl.Store.Ecto`)
    * `:max_depth` — default `2`
    * `:max_actors` — default `500`
    * `:max_requests_per_host` — default `100`
    * `:rate_limiter` — name of the limiter (default `AmicCrawl.RateLimiter`)
    * `:signing` — keyword passed to the client (`key_id`, `private_key`)
  """
  @spec crawl(String.t(), keyword()) :: {:ok, result()} | {:error, term()}
  def crawl(seed_url, opts \\ []) do
    ctx = %{
      client: Keyword.get(opts, :client, Client),
      store: Keyword.get(opts, :store, AmicCrawl.Store.Ecto),
      limiter: Keyword.get(opts, :rate_limiter, RateLimiter),
      client_opts: Keyword.get(opts, :signing, [])
    }

    frontier =
      Frontier.new(seed_url,
        max_depth: Keyword.get(opts, :max_depth, 2),
        max_actors: Keyword.get(opts, :max_actors, 500),
        max_requests_per_host: Keyword.get(opts, :max_requests_per_host, 100)
      )

    state = %{actors: 0, follows: 0, deferred: []}

    case walk(frontier, state, ctx) do
      {:ok, state, stopped} -> {:ok, Map.put(state, :stopped, stopped)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp walk(frontier, state, ctx) do
    case Frontier.pop(frontier) do
      :exhausted ->
        {:ok, state, :exhausted}

      {:ok, url, depth, frontier} ->
        case RateLimiter.acquire(Frontier.host_of(url), server: ctx.limiter) do
          {:error, :rate_limited, _retry_after} ->
            # Do not block: record the URL and stop this pass.
            {:ok, %{state | deferred: [url | state.deferred]}, :rate_limited}

          :ok ->
            case visit(url, depth, frontier, state, ctx) do
              {:ok, frontier, state} ->
                walk(frontier, state, ctx)

              {:rate_limited, _id} ->
                {:ok, %{state | deferred: [url | state.deferred]}, :rate_limited}
            end
        end
    end
  end

  defp visit(url, depth, frontier, state, ctx) do
    case ctx.client.fetch_actor(url, ctx.client_opts) do
      {:ok, doc} ->
        state = persist_actor(doc, state, ctx)

        # Do not spend a request on the following collection when the frontier
        # would refuse to enqueue anything from it.
        if depth >= frontier.opts[:max_depth] do
          {:ok, frontier, state}
        else
          collect_follows(doc, depth, frontier, state, ctx, url)
        end

      {:error, reason} ->
        # A single unreachable actor must not abort the whole crawl.
        Logger.warning("amic: could not fetch actor #{url}: #{inspect(reason)}")
        {:ok, frontier, state}
    end
  end

  defp collect_follows(doc, depth, frontier, state, ctx, url) do
    case fetch_follows(doc, ctx) do
      {:ok, targets} ->
        state = persist_follows(doc.id, targets, state, ctx)
        {:ok, Frontier.push(frontier, targets, depth), state}

      {:error, :rate_limited} ->
        # Surface this so the pass stops rather than silently continuing.
        {:rate_limited, doc.id}

      {:error, reason} ->
        Logger.warning("amic: could not fetch follows for #{url}: #{inspect(reason)}")
        {:ok, frontier, state}
    end
  end

  defp fetch_follows(%{following: nil}, _ctx), do: {:ok, []}

  defp fetch_follows(%{following: following_url}, ctx) do
    case RateLimiter.acquire(Frontier.host_of(following_url), server: ctx.limiter) do
      {:error, :rate_limited, _} -> {:error, :rate_limited}
      :ok -> ctx.client.fetch_collection(following_url, ctx.client_opts)
    end
  end

  defp persist_actor(doc, state, ctx) do
    case ctx.store.upsert_actor(doc) do
      :ok ->
        %{state | actors: state.actors + 1}

      {:error, reason} ->
        Logger.warning("amic: could not persist actor #{doc.id}: #{inspect(reason)}")
        state
    end
  end

  defp persist_follows(_follower_ap_id, [], state, _ctx), do: state

  defp persist_follows(follower_ap_id, targets, state, ctx) do
    Enum.reduce(targets, state, fn target, acc ->
      case ctx.store.insert_follow(follower_ap_id, target) do
        :ok -> %{acc | follows: acc.follows + 1}
        {:error, _} -> acc
      end
    end)
  end
end
