defmodule AmicCrawl.Worker.CrawlActor do
  @moduledoc """
  Oban worker that crawls one actor.

  Durable and retryable: if the node dies mid-crawl the job is retried rather
  than lost. This is the piece that turns the synchronous `AmicCrawl.Crawler`
  into a supervised, resumable crawl.

  ## Queue partitioning

  Jobs are enqueued on a queue derived from the actor's host, so a slow instance
  cannot starve the others. `queue/1` is the single place that mapping lives.

  ## Rate limiting

  The worker does **not** sleep on a busy host. `AmicCrawl.Crawler` returns
  `stopped: :rate_limited` with the deferred URLs, and the worker asks Oban to
  retry after the limiter's advised delay. Oban's scheduler does the waiting,
  not a blocked process.
  """

  use Oban.Worker, max_attempts: 5, unique: [period: 300, fields: [:args]]

  import Ecto.Query

  alias AmicActivitypub.Client
  alias AmicCrawl.{Crawler, Frontier}
  alias AmicCrawl.Store.Ecto, as: EctoStore
  alias AmicStore.{Actor, CrawlBudget, Follow, OptOutEntry, Repo}

  require Logger

  @default_backfill_batch 40
  @default_backfill_max_depth 1
  @default_backfill_max_actors 40
  @default_backfill_unique_seconds 3_600
  @attempt_cooldown_seconds 86_400

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"backfill_first_circle" => true} = args}) do
    target = Map.get(args, "limit", @default_backfill_batch)
    active = active_crawl_jobs_count()
    needed = max(target - active, 0)

    if needed == 0 do
      :ok
    else
      fetch_limit = min((active + needed) * 4, 400)

      candidates =
        fetch_limit
        |> uncrawled_first_circle_targets()
        |> Enum.filter(fn {url, _circle} -> backfill_eligible?(url) end)
        |> interleave_hosts_by_circle()

      queued = enqueue_up_to(candidates, needed)

      if queued > 0 do
        Logger.info("amic: queued circle crawl backfill for #{queued} actor(s)")
      end

      :ok
    end
  end

  def perform(%Oban.Job{args: %{"url" => url} = args, priority: priority}) do
    opts = crawl_opts(args, priority)
    store = Keyword.get(opts, :store, EctoStore)

    case Crawler.crawl(url, opts) do
      {:ok, %{deferred: [_ | _] = deferred} = result} ->
        # Work remains: some URLs were deferred because their host was busy or
        # over budget. Reschedule rather than block — Oban applies the backoff.
        #
        # This is keyed on `deferred` rather than on the stop reason: the crawl
        # now finishes even when a host is throttled, so a non-empty deferred
        # list is the real "come back later" signal.
        Logger.info(
          "amic: crawl deferred #{length(deferred)} URL(s) for #{url} " <>
            "(actors=#{result.actors}, follows=#{result.follows})"
        )

        {:snooze, snooze_seconds(length(deferred))}

      {:ok, result} ->
        mark_follows_attempted(url, store)

        Logger.info(
          "amic: crawl #{result.stopped} for #{url} " <>
            "(actors=#{result.actors}, follows=#{result.follows})"
        )

        :ok
    end
  end

  @doc """
  Map an actor's crawl circle (0 = direct request, 1 = first circle, 2 = second
  circle, ...) to an Oban job priority (`0..9`, lower is higher priority).
  """
  @spec priority_for_circle(non_neg_integer() | nil) :: 0..9
  def priority_for_circle(circle) when is_integer(circle) and circle >= 0, do: min(circle, 8)
  def priority_for_circle(_), do: 9

  @doc """
  Return up to `limit` discoverable, non-opted-out actor URLs whose follows have
  not been crawled yet, ordered strictly breadth-first by `crawl_circle`
  (0 -> 1 -> 2 -> ...).
  """
  @spec uncrawled_first_circle_urls(pos_integer()) :: [String.t()]
  def uncrawled_first_circle_urls(limit \\ @default_backfill_batch) do
    limit
    |> uncrawled_first_circle_targets()
    |> Enum.map(fn {url, _circle} -> url end)
  end

  @doc """
  Return up to `limit` `{ap_id, circle}` pairs for actors whose follows have not
  been crawled yet (and are not within the 24-hour retry cooldown), ordered
  breadth-first by circle.
  """
  @spec uncrawled_first_circle_targets(pos_integer()) :: [{String.t(), non_neg_integer() | nil}]
  def uncrawled_first_circle_targets(limit \\ @default_backfill_batch) do
    retry_before = attempt_retry_cutoff()

    Repo.all(
      from(target in Actor,
        left_join: f in Follow,
        on: f.followee_id == target.id,
        left_join: source in Actor,
        on:
          source.id == f.follower_id and source.id != target.id and not is_nil(source.indexed_at),
        left_join: o in OptOutEntry,
        on: o.ap_id == target.ap_id,
        where:
          is_nil(target.follows_crawled_at) and
            (is_nil(target.follows_attempted_at) or target.follows_attempted_at < ^retry_before) and
            target.discoverable == true and
            target.opted_out == false and
            target.active == true and
            is_nil(o.ap_id) and
            (not is_nil(target.crawl_circle) or not is_nil(source.id)),
        group_by: target.id,
        order_by: [
          asc_nulls_last: target.crawl_circle,
          asc_nulls_last: min(source.crawl_circle),
          asc_nulls_last: target.follows_attempted_at,
          desc_nulls_last: max(source.indexed_at),
          asc: target.id
        ],
        limit: ^limit,
        select: {
          target.ap_id,
          fragment("COALESCE(?, ? + 1)", target.crawl_circle, min(source.crawl_circle))
        }
      )
    )
  end

  defp enqueue_up_to(candidates, needed) do
    Enum.reduce_while(candidates, 0, fn {url, circle}, acc ->
      if acc >= needed do
        {:halt, acc}
      else
        job =
          new_job(url,
            max_depth: @default_backfill_max_depth,
            max_actors: @default_backfill_max_actors,
            priority: priority_for_circle(circle),
            unique: [period: @default_backfill_unique_seconds, fields: [:args]]
          )

        case Oban.insert(job) do
          {:ok, %{conflict?: false}} -> {:cont, acc + 1}
          _ -> {:cont, acc}
        end
      end
    end)
  end

  # Preserve strict circle order (0, 1, 2, ..., nil) while interleaving hosts
  # within each circle so workers spread load across remote instances.
  defp interleave_hosts_by_circle(targets) do
    targets
    |> Enum.chunk_by(fn {_url, circle} -> circle end)
    |> Enum.flat_map(&round_robin_by_host/1)
  end

  defp round_robin_by_host(entries) do
    grouped =
      entries
      |> Enum.group_by(fn {url, _circle} -> Frontier.host_of(url) end)
      |> Map.values()

    do_round_robin(grouped, [])
  end

  defp do_round_robin([], acc), do: Enum.reverse(acc)

  defp do_round_robin(buckets, acc) do
    {heads, rest} =
      Enum.reduce(buckets, {[], []}, fn
        [head | tail], {h_acc, r_acc} ->
          r_acc = if tail == [], do: r_acc, else: [tail | r_acc]
          {[head | h_acc], r_acc}

        [], pair ->
          pair
      end)

    do_round_robin(Enum.reverse(rest), Enum.reverse(heads) ++ acc)
  end

  defp active_crawl_jobs_count do
    worker_name = inspect(__MODULE__)

    Repo.one(
      from(j in Oban.Job,
        where:
          j.worker == ^worker_name and
            j.state in ["available", "executing", "scheduled", "retryable"] and
            fragment("? ->> 'url' IS NOT NULL", j.args),
        select: count(j.id)
      )
    ) || 0
  rescue
    _ -> 0
  end

  defp attempt_retry_cutoff do
    DateTime.utc_now()
    |> DateTime.add(-@attempt_cooldown_seconds, :second)
    |> DateTime.truncate(:second)
  end

  defp mark_follows_attempted(url, store) do
    if Code.ensure_loaded?(store) and function_exported?(store, :mark_follows_attempted, 1) do
      _ = store.mark_follows_attempted(url)
    end

    :ok
  end

  defp backfill_eligible?(url) do
    Client.safe_url?(url) and not budget_exhausted?(url)
  end

  defp budget_exhausted?(url) do
    case URI.parse(url) do
      %URI{host: <<_::utf8, _::binary>> = host} ->
        CrawlBudget.status(host).exhausted

      _ ->
        true
    end
  rescue
    _ -> false
  end

  @doc """
  Queue name for a given actor URL.

  One queue per host keeps a slow instance from starving the rest. The queue
  name is sanitised because Postgres identifiers and Oban queue names are not
  arbitrary strings.
  """
  @spec queue_for(String.t()) :: String.t()
  def queue_for(url) do
    host =
      case URI.parse(url) do
        %URI{host: nil} -> "unknown"
        %URI{host: host} -> host
      end

    "crawl_" <> String.replace(host, ~r/[^a-zA-Z0-9_]/, "_")
  end

  @doc """
  Build an Oban changeset for crawling `url`.

  ## Options

    * `:max_depth`, `:max_actors` — passed through to the crawler
    * `:queue` — override the host-derived queue
    * `:priority` — Oban job priority (`0..9`, lower runs first; default `0`)
    * `:scheduled_at` — schedule for later
  """
  @spec new_job(String.t(), keyword()) :: Oban.Job.changeset()
  def new_job(url, opts \\ []) do
    args =
      %{"url" => url}
      |> put_unless_nil("max_depth", Keyword.get(opts, :max_depth))
      |> put_unless_nil("max_actors", Keyword.get(opts, :max_actors))

    opts =
      opts
      |> Keyword.put_new(:queue, :crawl_default)
      |> Keyword.take([:queue, :priority, :scheduled_at, :max_attempts, :unique])

    new(args, opts)
  end

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  defp crawl_opts(args, priority) do
    seed_circle = if priority in [nil, 0], do: 0, else: nil

    [
      max_depth: Map.get(args, "max_depth"),
      max_actors: Map.get(args, "max_actors"),
      seed_circle: seed_circle
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Keyword.merge(collaborator_opts(args))
  end

  # Collaborators and politeness switches are injectable through job args so
  # tests can run the worker without a network or a live instance. In production
  # the args are absent and the defaults (enforce robots and budgets) apply.
  defp collaborator_opts(args) do
    Enum.reject(
      [
        client: module_arg(args, "client"),
        store: module_arg(args, "store"),
        robots: atom_arg(args, "robots"),
        budget: atom_arg(args, "budget")
      ],
      fn {_k, v} -> is_nil(v) end
    )
  end

  defp module_arg(args, key) do
    case Map.get(args, key) do
      nil -> nil
      name -> Module.concat([name])
    end
  end

  # Politeness switches are atoms: `:enforce` (default) or `:ignore`.
  defp atom_arg(args, key) do
    case Map.get(args, key) do
      nil -> nil
      "ignore" -> :ignore
      "enforce" -> :enforce
      _other -> nil
    end
  end

  # Back off proportionally to how much work was deferred, capped so a job
  # never sleeps for an unreasonable period.
  defp snooze_seconds(deferred_count) do
    min(deferred_count, 30)
  end
end
