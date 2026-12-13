defmodule AmicStore.DeferredQueue do
  @moduledoc """
  Persisted queue of crawl URLs that could not be fetched yet.

  A crawl defers a URL when its host is rate limited or over budget. Without
  persistence that work is forgotten: the crawl reports what it skipped and then
  loses it, so a large crawl never finishes — it repeatedly reaches the same
  wall and reports the same deferrals.

  This closes that loop. Deferred URLs survive the process, so an Oban worker
  that snoozes and restarts finds the work still waiting.

  ## Backoff

  Each URL carries `next_attempt_at`, computed from its attempt count with
  exponential backoff. A URL that keeps failing backs off further rather than
  being retried forever at the same cadence.

  ## Why not Oban jobs

  Oban already schedules *crawl roots*. Deferred URLs are a finer granularity —
  thousands per root — and putting each in `oban_jobs` would bloat that table
  and conflate two different retry policies. A plain table with a `due/2` query
  is simpler and cheaper.
  """

  import Ecto.Query

  alias AmicStore.{DeferredUrl, Repo}

  @default_backoff_seconds 60
  @max_backoff_seconds 86_400

  @doc """
  Record a URL as deferred.

  Idempotent on `(url, seed)`: deferring the same URL twice increments its
  attempt count rather than queueing a duplicate.
  """
  @spec push(String.t(), String.t(), keyword()) :: :ok | {:error, term()}
  def push(url, seed, opts \\ []) when is_binary(url) and is_binary(seed) do
    depth = Keyword.get(opts, :depth, 0)
    reason = Keyword.get(opts, :reason, "rate_limited")
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    case Repo.get_by(DeferredUrl, url: url, seed: seed) do
      nil ->
        %DeferredUrl{}
        |> DeferredUrl.changeset(%{
          url: url,
          seed: seed,
          depth: depth,
          reason: reason,
          attempts: 1,
          next_attempt_at: backoff_at(1)
        })
        |> Repo.insert(on_conflict: :nothing)
        |> case do
          {:ok, _} -> :ok
          {:error, reason} -> {:error, reason}
        end

      existing ->
        attempts = existing.attempts + 1

        existing
        |> DeferredUrl.changeset(%{
          depth: depth,
          reason: reason,
          attempts: attempts,
          next_attempt_at: backoff_at(attempts),
          updated_at: now
        })
        |> Repo.update()
        |> case do
          {:ok, _} -> :ok
          {:error, reason} -> {:error, reason}
        end
    end
  end

  @doc """
  URLs for `seed` that are due to be retried, oldest first.

  ## Options

    * `:limit` — max rows (default `100`)
    * `:now` — reference time (default `DateTime.utc_now/0`)
  """
  @spec due(String.t(), keyword()) :: [%{url: String.t(), depth: non_neg_integer()}]
  def due(seed, opts \\ []) when is_binary(seed) do
    limit = Keyword.get(opts, :limit, 100)
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    Repo.all(
      from(d in DeferredUrl,
        where:
          d.seed == ^seed and
            (is_nil(d.next_attempt_at) or d.next_attempt_at <= ^now),
        order_by: [asc: d.next_attempt_at, asc: d.id],
        limit: ^limit,
        select: %{url: d.url, depth: d.depth}
      )
    )
  end

  @doc """
  Remove a URL from the queue, having fetched it successfully.
  """
  @spec resolve(String.t(), String.t()) :: :ok
  def resolve(url, seed) when is_binary(url) and is_binary(seed) do
    Repo.delete_all(from(d in DeferredUrl, where: d.url == ^url and d.seed == ^seed))
    :ok
  end

  @doc """
  How many URLs are waiting for `seed`, due or not.
  """
  @spec pending(String.t()) :: non_neg_integer()
  def pending(seed) when is_binary(seed) do
    Repo.aggregate(from(d in DeferredUrl, where: d.seed == ^seed), :count)
  end

  @doc """
  Clear the queue for `seed`. Intended for tests and operator intervention.
  """
  @spec clear(String.t()) :: :ok
  def clear(seed) when is_binary(seed) do
    Repo.delete_all(from(d in DeferredUrl, where: d.seed == ^seed))
    :ok
  end

  @doc """
  The backoff for a given attempt count: 60s, 120s, 240s, … capped at a day.
  """
  @spec backoff_seconds(pos_integer()) :: pos_integer()
  def backoff_seconds(attempts) when attempts >= 1 do
    min(@default_backoff_seconds * Integer.pow(2, attempts - 1), @max_backoff_seconds)
  end

  defp backoff_at(attempts) do
    DateTime.utc_now()
    |> DateTime.add(backoff_seconds(attempts), :second)
    |> DateTime.truncate(:second)
  end
end
