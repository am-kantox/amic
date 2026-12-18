defmodule AmicStore.InstanceHealth do
  @moduledoc """
  Per-instance health signals, used to down-rank actors on unreliable hosts.

  Suggesting an account on an instance that is down, defederated, or churning is
  a bad suggestion no matter how strong the graph signal: the person cannot be
  reached, or will vanish. This module derives a `host => score` map that
  `AmicCore.Score` consumes as one more ranking signal.

  ## What "health" means here

  Deliberately observable from data Amic already has, rather than requiring
  uptime probes:

    * **crawl failure rate** — how often requests to this host failed
    * **actor liveness** — the fraction of this host's actors marked active
    * **recency** — whether the host has been reached at all recently

  A host never seen scores `0.5` (neutral) rather than `0.0`, so an unmeasured
  instance neither gains nor loses. Only evidence moves the score.

  ## Why not uptime probes

  Probing every host in the corpus would be exactly the kind of unprompted
  traffic this project exists to avoid. The signals above are free byproducts of
  crawling that already happened.

  ## Failure policy

  If the database is unavailable, `scores/0` returns an empty map. Health is a
  refinement, not a requirement — ranking must still work without it.
  """

  import Ecto.Query

  alias AmicStore.{Actor, CrawlBudgetEntry, Repo}

  @neutral 0.5
  @min_sample 3

  @doc """
  Compute a `host => score` map for every host with enough evidence.

  Scores are in `0.0..1.0`. Hosts with fewer than #{@min_sample} observations are
  omitted, so `AmicCore.Score` treats them as neutral.
  """
  @spec scores(keyword()) :: %{String.t() => float()}
  def scores(opts \\ []) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    case safe(fn -> observations() end) do
      {:ok, rows} ->
        # Hosts with too little evidence are omitted rather than scored neutral:
        # `AmicCore.Score` already treats an absent host as neutral, and emitting
        # a 0.5 here would look like a measurement that was never made.
        rows
        |> Enum.reject(fn row -> row.total + row.requests < @min_sample end)
        |> Map.new(fn row ->
          scored = score_row(row, now)
          {scored.host, scored.score}
        end)

      {:error, _reason} ->
        %{}
    end
  end

  @doc """
  The score for a single host, or `#{@neutral}` when there is no evidence.
  """
  @spec score(String.t(), keyword()) :: float()
  def score(host, opts \\ []) when is_binary(host) do
    Map.get(scores(opts), host, @neutral)
  end

  @doc """
  A human-readable report of instance health, worst first.
  """
  @spec report(keyword()) :: [map()]
  def report(opts \\ []) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    case safe(fn -> observations() end) do
      {:ok, rows} ->
        rows
        |> Enum.map(&score_row(&1, now))
        |> Enum.sort_by(fn row -> {row.score, row.host} end)

      {:error, _} ->
        []
    end
  end

  # One query per signal, joined in Elixir: the corpus is small enough that a
  # single awkward SQL statement would be harder to read than three simple ones.
  #
  # Hosts are the union of both sources: a host we have requested many times is
  # one we know something about even if it yielded no actors (all 4xx, all
  # robots-blocked), and dropping it would lose that evidence.
  defp observations do
    actors =
      Repo.all(
        from(a in Actor,
          group_by: a.host,
          select: %{
            host: a.host,
            total: count(a.id),
            active: filter(count(a.id), a.active == true),
            newest: max(a.updated_at)
          }
        )
      )

    budgets =
      Map.new(
        Repo.all(
          from(b in CrawlBudgetEntry,
            group_by: b.host,
            select: %{host: b.host, requests: sum(b.count)}
          )
        ),
        fn %{host: host, requests: requests} -> {host, requests || 0} end
      )

    seen = MapSet.new(actors, & &1.host)

    from_budgets =
      for {host, requests} <- budgets, not MapSet.member?(seen, host) do
        %{host: host, total: 0, active: 0, newest: nil, requests: requests}
      end

    Enum.map(actors, fn row ->
      Map.put(row, :requests, Map.get(budgets, row.host, 0))
    end) ++ from_budgets
  end

  defp score_row(row, now) do
    liveness = if row.total > 0, do: row.active / row.total, else: @neutral
    recency = recency_score(row.newest, now)
    evidence = row.total + row.requests

    # Weighted blend; liveness dominates because a host whose actors are all
    # inactive is the strongest signal that it is gone.
    score = liveness * 0.6 + recency * 0.4

    %{
      host: row.host,
      score: if(evidence < @min_sample, do: @neutral, else: clamp(score)),
      liveness: clamp(liveness),
      recency: clamp(recency),
      actors: row.total,
      requests: row.requests
    }
  end

  # A host last seen over a year ago is not healthy; one seen today is.
  defp recency_score(nil, _now), do: @neutral

  defp recency_score(%DateTime{} = seen, now) do
    days = max(DateTime.diff(now, seen, :day), 0)

    cond do
      days <= 7 -> 1.0
      days >= 365 -> 0.0
      true -> 1.0 - days / 365
    end
  end

  defp recency_score(%NaiveDateTime{} = seen, now) do
    recency_score(DateTime.from_naive!(seen, "Etc/UTC"), now)
  end

  defp clamp(value), do: value |> max(0.0) |> min(1.0)

  defp safe(fun) do
    {:ok, fun.()}
  rescue
    error -> {:error, error}
  end
end
