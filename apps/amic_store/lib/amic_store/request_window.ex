defmodule AmicStore.RequestWindow do
  @moduledoc """
  A shared once-per-window gate, durable across nodes.

  `AmicApi.HourlyLimit` keeps its windows in ETS, which is per-node: in a
  multi-node deployment each node would admit one request, so the effective limit
  multiplies by the node count. This table makes the window genuinely shared.

  ## Why Postgres and not Redis

  Amic already runs Postgres. Adding Redis to enforce one row per actor per hour
  would be a second stateful service to operate, back up, and fail over — for a
  table that will hold a few thousand rows. The check is a single
  `INSERT ... ON CONFLICT DO NOTHING` with a `RETURNING`, which is atomic without
  a transaction.

  ## Atomicity

  The claim is one statement:

      INSERT INTO request_windows (key, expires_at) VALUES ($1, $2)
      ON CONFLICT (key) DO UPDATE SET expires_at = EXCLUDED.expires_at
      WHERE request_windows.expires_at <= $3
      RETURNING expires_at

  A row is returned only when the insert succeeded *or* the conflict clause
  fired — that is, when the caller won the window. No row means someone else
  holds it. Two nodes racing produce exactly one winner.

  ## Failure policy

  If the database is unavailable, `acquire/2` returns `{:error, :unavailable}`.
  The caller decides: `AmicApi.HourlyLimit` fails **open** here, because refusing
  every request during a database blip is worse than briefly exceeding a
  politeness budget that exists to protect our own capacity.

  ## Pruning

  Expired rows are worthless but not free: a table that grows without bound slows
  every claim's index lookup and eventually costs real disk. Rows are removed two
  ways:

    * **opportunistically**, on a small fraction of claims, so the table stays
      bounded without a scheduler — the sweep is cheap and amortised
    * **explicitly**, via `prune/1`, for a nightly job that wants a guaranteed
      bound

  Opportunistic pruning is deliberately probabilistic rather than every-write:
  a `DELETE` on every claim would double the write cost of a hot path for a table
  that only needs sweeping occasionally.
  """

  import Ecto.Query

  require Logger

  alias AmicStore.{Repo, RequestWindowEntry}

  @default_window_seconds 3_600
  # One claim in this many triggers a sweep. At a steady 10 req/s that is roughly
  # one sweep every ten seconds; at 0.1 req/s, roughly every three hours.
  @prune_every 100

  @doc """
  Try to claim `key` for `window_seconds`.

  Returns `:ok` when the caller won the window, or
  `{:error, :rate_limited, retry_after_seconds}` when someone else holds it.
  """
  @spec acquire(String.t(), keyword()) ::
          :ok | {:error, :rate_limited, non_neg_integer()} | {:error, :unavailable}
  def acquire(key, opts \\ []) when is_binary(key) do
    window = Keyword.get(opts, :window_seconds, window_seconds())
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    expires_at = DateTime.truncate(DateTime.add(now, window, :second), :second)

    maybe_prune()

    case claim(key, expires_at, now) do
      {:ok, claimed_until} ->
        # `Repo.query/2` returns a `NaiveDateTime` for a `utc_datetime` column, so
        # the comparison has to be made in the same type.
        claimed = to_naive(claimed_until)
        wanted = to_naive(expires_at)

        case NaiveDateTime.compare(claimed, wanted) do
          :eq ->
            :ok

          _ ->
            {:error, :rate_limited, max(NaiveDateTime.diff(claimed, to_naive(now), :second), 0)}
        end

      :not_won ->
        {:error, :rate_limited, retry_after(key, now)}

      {:error, _reason} ->
        {:error, :unavailable}
    end
  end

  defp to_naive(%DateTime{} = dt), do: DateTime.to_naive(dt)
  defp to_naive(%NaiveDateTime{} = ndt), do: ndt

  @doc """
  Delete windows that expired before `now`.

  Returns the number of rows removed. Safe to call from a scheduled job; a
  concurrent claim for the same key simply re-inserts it.

  ## Options

    * `:now` — reference time (default `DateTime.utc_now/0`)
  """
  @spec prune(keyword()) :: non_neg_integer()
  def prune(opts \\ []) do
    now = DateTime.truncate(Keyword.get_lazy(opts, :now, &DateTime.utc_now/0), :second)

    {count, _} = Repo.delete_all(from(w in RequestWindowEntry, where: w.expires_at <= ^now))
    count
  rescue
    # Pruning is housekeeping: a failure must never fail the request that
    # triggered it.
    error ->
      Logger.debug("amic: could not prune request windows: #{inspect(error)}")
      0
  end

  # Sweep every Nth claim, so the table stays bounded without a scheduler and
  # without paying a DELETE on every write.
  #
  # A counter rather than `:rand.uniform/1`: randomness in a hot path is both
  # harder to test and, in practice, was not firing reliably. A counter gives a
  # guaranteed cadence — exactly one sweep per `@prune_every` claims.
  defp maybe_prune do
    count = :atomics.add_get(counter(), 1, 1)

    if rem(count, @prune_every) == 0 do
      # Sweep against the *wall clock*, not the caller's `now`: the sweep is
      # housekeeping about real elapsed time, and a caller passing a synthetic
      # `now` (tests, backfills) must not distort it.
      prune()
    end

    :ok
  end

  # A process-independent counter, so the cadence holds across concurrent
  # callers rather than being per-process.
  defp counter do
    case :persistent_term.get({__MODULE__, :counter}, nil) do
      nil ->
        ref = :atomics.new(1, signed: false)
        :persistent_term.put({__MODULE__, :counter}, ref)
        ref

      ref ->
        ref
    end
  end

  @doc """
  How many rows are currently stored, including expired ones.

  Exposed so an operator can see whether pruning is keeping up.
  """
  @spec size() :: non_neg_integer()
  def size do
    Repo.aggregate(RequestWindowEntry, :count)
  rescue
    _ -> 0
  end

  @doc """
  When `key` may next be requested, in seconds from `now`.

  Returns `0` when it may be requested immediately.
  """
  @spec retry_after(String.t(), DateTime.t()) :: non_neg_integer()
  def retry_after(key, now \\ DateTime.utc_now()) do
    case Repo.one(from(w in RequestWindowEntry, where: w.key == ^key, select: w.expires_at)) do
      nil -> 0
      expires_at -> max(DateTime.diff(expires_at, now, :second), 0)
    end
  rescue
    _ -> 0
  end

  @doc """
  Clear all windows. Intended for tests.
  """
  @spec clear() :: :ok
  def clear do
    Repo.delete_all(RequestWindowEntry)
    :ok
  rescue
    _ -> :ok
  end

  @doc "The configured window in seconds."
  @spec window_seconds() :: pos_integer()
  def window_seconds do
    Application.get_env(:amic_api, :graph_request_window_seconds, @default_window_seconds)
  end

  # One statement, atomic without a transaction.
  defp claim(key, expires_at, now) do
    now = DateTime.truncate(now, :second)

    query = """
    INSERT INTO request_windows (key, expires_at, inserted_at, updated_at)
    VALUES ($1, $2, $3, $3)
    ON CONFLICT (key) DO UPDATE SET expires_at = EXCLUDED.expires_at, updated_at = EXCLUDED.updated_at
    WHERE request_windows.expires_at <= $4
    RETURNING expires_at
    """

    case Repo.query(query, [key, expires_at, now, now]) do
      {:ok, %{rows: [[claimed_until]]}} -> {:ok, claimed_until}
      {:ok, %{rows: []}} -> :not_won
      {:error, reason} -> {:error, reason}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:error, error}
  end
end
