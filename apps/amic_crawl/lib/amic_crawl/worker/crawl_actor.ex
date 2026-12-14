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

  alias AmicCrawl.Crawler

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"url" => url} = args}) do
    opts = crawl_opts(args)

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
        Logger.info(
          "amic: crawl #{result.stopped} for #{url} " <>
            "(actors=#{result.actors}, follows=#{result.follows})"
        )

        :ok

      {:error, reason} ->
        Logger.warning("amic: crawl failed for #{url}: #{inspect(reason)}")
        {:error, reason}
    end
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
      |> Keyword.take([:queue, :scheduled_at, :max_attempts, :unique])

    new(args, opts)
  end

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  defp crawl_opts(args) do
    [
      max_depth: Map.get(args, "max_depth"),
      max_actors: Map.get(args, "max_actors")
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Keyword.merge(collaborator_opts(args))
  end

  # Collaborators and politeness switches are injectable through job args so
  # tests can run the worker without a network or a live instance. In production
  # the args are absent and the defaults (enforce robots and budgets) apply.
  defp collaborator_opts(args) do
    [
      client: module_arg(args, "client"),
      store: module_arg(args, "store"),
      robots: atom_arg(args, "robots"),
      budget: atom_arg(args, "budget")
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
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
