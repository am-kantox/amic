defmodule AmicApi.AutoCrawl do
  @moduledoc """
  Guarded on-demand crawl enqueueing when a requested actor is not yet indexed.

  Turns a dead-end `404` into a `202 Accepted` while preventing abuse:

    * validates `AmicActivitypub.Client.safe_url?/1` (SSRF guard, HTTPS/HTTP only)
    * refuses actors already in `AmicStore.OptOut`
    * skips hosts whose daily `AmicStore.CrawlBudget` is already exhausted
    * deduplicates per actor for 1 hour via Oban uniqueness and caps on-demand
      crawls to `max_depth: 2, max_actors: 100`
  """

  alias AmicActivitypub.Client
  alias AmicApi.ActorId
  alias AmicCrawl.Worker.CrawlActor
  alias AmicStore.{CrawlBudget, OptOut}

  @default_max_depth 2
  @default_max_actors 100
  @default_unique_seconds 3_600

  @doc """
  Attempt to enqueue a polite crawl for `ap_id`.

  Returns `{:queued, ap_id}` when a job was enqueued (or already queued via Oban
  uniqueness), or `:skipped` when auto-crawling is disabled or the URL fails
  safety/politeness checks.
  """
  @spec maybe_enqueue(String.t() | nil, keyword()) :: {:queued, String.t()} | :skipped
  def maybe_enqueue(ap_id, opts \\ [])

  def maybe_enqueue(ap_id, opts) when is_binary(ap_id) do
    enabled = Keyword.get(opts, :enabled, enabled?())
    target = ActorId.normalize_url(ap_id)

    with true <- enabled,
         true <- valid_target_url?(target, opts),
         false <- opted_out?(ap_id),
         false <- budget_exhausted?(target) do
      enqueue(target, opts)
    else
      _ -> :skipped
    end
  end

  def maybe_enqueue(_ap_id, _opts), do: :skipped

  @doc "Whether on-demand auto-crawling is enabled."
  @spec enabled?() :: boolean()
  def enabled? do
    Application.get_env(:amic_api, :auto_crawl_on_miss, true) == true
  end

  defp valid_target_url?(ap_id, opts) do
    require_https = Keyword.get(opts, :require_https, true)

    Client.safe_url?(ap_id) and
      (not require_https or URI.parse(ap_id).scheme == "https")
  end

  defp opted_out?(ap_id) do
    ap_id
    |> ActorId.candidate_ap_ids()
    |> Enum.any?(&OptOut.opted_out?/1)
  rescue
    _ -> false
  end

  defp budget_exhausted?(ap_id) do
    case URI.parse(ap_id) do
      %URI{host: <<_::utf8, _::binary>> = host} ->
        CrawlBudget.status(host).exhausted

      _ ->
        true
    end
  rescue
    _ -> false
  end

  defp enqueue(ap_id, opts) do
    unique_seconds = Keyword.get(opts, :unique_seconds, @default_unique_seconds)

    job =
      CrawlActor.new_job(ap_id,
        max_depth: Keyword.get(opts, :max_depth, @default_max_depth),
        max_actors: Keyword.get(opts, :max_actors, @default_max_actors),
        priority: Keyword.get(opts, :priority, 0),
        unique: [period: unique_seconds, fields: [:args]]
      )

    inserter = Keyword.get(opts, :inserter, &Oban.insert/1)

    case inserter.(job) do
      {:ok, _job} -> {:queued, ap_id}
      _ -> :skipped
    end
  rescue
    _ -> :skipped
  end
end
