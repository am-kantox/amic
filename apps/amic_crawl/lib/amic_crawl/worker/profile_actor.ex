defmodule AmicCrawl.Worker.ProfileActor do
  @moduledoc """
  Lightweight Oban worker that fetches an actor's public outbox (up to 100
  latest toots) and builds their `AmicNlp.Content` profile (`actor_topics` +
  `actors.langs`) without expanding their follow graph.

  Runs in two modes:

    * **Per-actor (`%{"ap_id" => ap_id}`):** fetches the actor's outbox politely
      (enforcing `robots.txt`, `CrawlBudget`, and `RateLimiter`, snoozing on
      rate-limit instead of silently dropping) and computes their profile.
    * **Backfill (`%{"backfill" => true}`):** scheduled every 15 minutes via
      `Oban.Plugins.Cron`; finds discoverable, non-opted-out actors in `actors`
      that have no `actor_topics` yet and enqueues a bounded batch of per-actor
      jobs.
  """

  use Oban.Worker,
    queue: :profile_default,
    max_attempts: 4,
    unique: [period: 3_600, fields: [:args]]

  import Ecto.Query

  alias AmicActivitypub.Client
  alias AmicCrawl.{ContentSummary, Frontier, RateLimiter, Robots}
  alias AmicCrawl.Store.Ecto, as: EctoStore
  alias AmicCrawl.Worker.{BuildProfile, CrawlActor}
  alias AmicNlp.{Content, Language, Llm}
  alias AmicStore.{Actor, ActorTopic, CrawlBudget, OptOut, OptOutEntry, Repo}

  require Logger

  @default_backfill_batch 50
  @default_snooze_seconds 15
  @attempt_cooldown_seconds 86_400

  @doc "Build an Oban changeset for profiling `ap_id`."
  @spec new_job(String.t(), keyword()) :: Oban.Job.changeset()
  def new_job(ap_id, opts \\ []) when is_binary(ap_id) do
    args =
      case Keyword.get(opts, :outbox_url) do
        <<_::utf8, _::binary>> = url -> %{"ap_id" => ap_id, "outbox_url" => url}
        _ -> %{"ap_id" => ap_id}
      end

    job_opts = Keyword.take(opts, [:queue, :priority, :scheduled_at, :max_attempts, :unique])
    new(args, job_opts)
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"backfill" => true} = args}) do
    target = Map.get(args, "limit", @default_backfill_batch)
    active = active_profile_jobs_count()
    needed = max(target - active, 0)

    if needed == 0 do
      :ok
    else
      fetch_limit = min((active + needed) * 4, 400)

      candidates =
        fetch_limit
        |> unprofiled_actor_targets()
        |> Enum.filter(fn {ap_id, _circle} -> backfill_eligible?(ap_id) end)
        |> interleave_hosts_by_circle()

      queued = enqueue_up_to(candidates, needed)

      if queued > 0 do
        Logger.info("amic: queued content profile backfill for #{queued} actor(s)")
      end

      :ok
    end
  end

  def perform(%Oban.Job{args: %{"ap_id" => ap_id} = args}) when is_binary(ap_id) do
    opts = worker_opts(args)

    cond do
      not Client.safe_url?(ap_id) ->
        :ok

      opted_out?(ap_id) ->
        :ok

      true ->
        profile_one(ap_id, Map.get(args, "outbox_url"), opts)
    end
  end

  @doc """
  Return up to `limit` discoverable, non-opted-out actor `ap_id`s that have no
  `actor_topics` rows yet, or (when an LLM is configured) no summary younger
  than the cache TTL, ordered breadth-first by `crawl_circle`.
  """
  @spec unprofiled_actor_ids(pos_integer()) :: [String.t()]
  def unprofiled_actor_ids(limit \\ @default_backfill_batch) do
    limit
    |> unprofiled_actor_targets()
    |> Enum.map(fn {ap_id, _circle} -> ap_id end)
  end

  @doc """
  Return up to `limit` `{ap_id, circle}` pairs needing profiling or summary
  refresh, skipping actors attempted within the 24-hour cooldown and ordered
  strictly breadth-first by `crawl_circle` (0 -> 1 -> 2 -> ...).
  """
  @spec unprofiled_actor_targets(pos_integer()) :: [{String.t(), non_neg_integer() | nil}]
  def unprofiled_actor_targets(limit \\ @default_backfill_batch) do
    include_missing_summary = Llm.available?()
    stale_before = stale_cutoff()
    retry_before = attempt_retry_cutoff()

    base =
      from(a in Actor,
        left_join: t in ActorTopic,
        on: t.actor_id == a.id,
        left_join: o in OptOutEntry,
        on: o.ap_id == a.ap_id,
        where:
          a.discoverable == true and
            a.opted_out == false and
            a.active == true and
            is_nil(o.ap_id) and
            (is_nil(a.profile_attempted_at) or a.profile_attempted_at < ^retry_before)
      )

    filtered =
      if include_missing_summary do
        from([a, t, _o] in base,
          where:
            is_nil(t.id) or is_nil(a.content_summary) or
              is_nil(a.summary_updated_at) or a.summary_updated_at < ^stale_before
        )
      else
        from([_a, t, _o] in base, where: is_nil(t.id))
      end

    Repo.all(
      from([a, _t, _o] in filtered,
        group_by: a.id,
        order_by: [
          asc_nulls_last: a.crawl_circle,
          asc_nulls_last: a.profile_attempted_at,
          desc_nulls_last: a.indexed_at,
          asc: a.id
        ],
        limit: ^limit,
        select: {a.ap_id, a.crawl_circle}
      )
    )
  end

  # A summary older than the TTL is treated as missing, so the backfill
  # regenerates it instead of leaving a stale summary in place forever.
  defp stale_cutoff do
    DateTime.utc_now()
    |> DateTime.add(-ContentSummary.ttl_days() * 86_400, :second)
    |> DateTime.truncate(:second)
  end

  defp attempt_retry_cutoff do
    DateTime.utc_now()
    |> DateTime.add(-@attempt_cooldown_seconds, :second)
    |> DateTime.truncate(:second)
  end

  defp enqueue_up_to(candidates, needed) do
    Enum.reduce_while(candidates, 0, fn {ap_id, circle}, acc ->
      if acc >= needed do
        {:halt, acc}
      else
        job = new_job(ap_id, priority: CrawlActor.priority_for_circle(circle))

        case Oban.insert(job) do
          {:ok, %{conflict?: false}} -> {:cont, acc + 1}
          _ -> {:cont, acc}
        end
      end
    end)
  end

  defp interleave_hosts_by_circle(targets) do
    targets
    |> Enum.chunk_by(fn {_ap_id, circle} -> circle end)
    |> Enum.flat_map(&round_robin_by_host/1)
  end

  defp round_robin_by_host(entries) do
    grouped =
      entries
      |> Enum.group_by(fn {ap_id, _circle} -> Frontier.host_of(ap_id) end)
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

  defp active_profile_jobs_count do
    worker_name = inspect(__MODULE__)

    Repo.one(
      from(j in Oban.Job,
        where:
          j.worker == ^worker_name and
            j.state in ["available", "executing", "scheduled", "retryable"] and
            fragment("? ->> 'ap_id' IS NOT NULL", j.args),
        select: count(j.id)
      )
    ) || 0
  rescue
    _ -> 0
  end

  defp backfill_eligible?(ap_id) do
    Client.safe_url?(ap_id) and not budget_exhausted?(ap_id)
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

  defp profile_one(ap_id, known_outbox, opts) do
    with {:ok, actor_id, outbox_url} <- resolve_outbox(ap_id, known_outbox, opts),
         :ok <- gate_url(outbox_url, opts),
         {:ok, posts} <- fetch_outbox(outbox_url, opts) do
      persist_posts(actor_id, posts, opts.store)

      if posts != [] do
        extra_topics =
          case ContentSummary.maybe_summarise(actor_id, posts, store: opts.store) do
            {:ok, %{topics: llm_topics}} -> llm_topics
            {:cached, %{topics: llm_topics}} -> llm_topics
            _ -> []
          end

        _ =
          BuildProfile.perform(%Oban.Job{
            args: %{"ap_id" => actor_id, "extra_topics" => extra_topics}
          })
      end

      mark_profile_attempted(actor_id, opts.store)
      :ok
    else
      {:snooze, seconds} ->
        {:snooze, seconds}

      :skip ->
        mark_profile_attempted(ap_id, opts.store)
        :ok

      {:error, :rate_limited} ->
        {:snooze, @default_snooze_seconds}

      {:error, :budget_exhausted} ->
        :ok

      {:error, :robots_disallowed} ->
        mark_profile_attempted(ap_id, opts.store)
        :ok

      {:error, reason} ->
        mark_profile_attempted(ap_id, opts.store)
        Logger.warning("amic: profile fetch failed for #{ap_id}: #{inspect(reason)}")
        :ok
    end
  end

  defp mark_profile_attempted(ap_id, store) do
    if Code.ensure_loaded?(store) and function_exported?(store, :mark_profile_attempted, 1) do
      _ = store.mark_profile_attempted(ap_id)
    end

    :ok
  end

  defp resolve_outbox(ap_id, <<_::utf8, _::binary>> = outbox_url, _opts) do
    {:ok, ap_id, outbox_url}
  end

  defp resolve_outbox(ap_id, _nil_outbox, opts) do
    with :ok <- gate_url(ap_id, opts),
         {:ok, doc} <- opts.client.fetch_actor(ap_id, opts.client_opts) do
      _ = opts.store.upsert_actor(doc)

      cond do
        Map.get(doc, :opted_out, false) ->
          :skip

        Map.get(doc, :discoverable, true) == false or Map.get(doc, :indexable, true) == false ->
          :skip

        is_binary(doc.outbox) and doc.outbox != "" ->
          {:ok, doc.id || ap_id, doc.outbox}

        true ->
          :skip
      end
    end
  end

  defp fetch_outbox(outbox_url, opts) do
    fetch_opts =
      opts.client_opts
      |> Keyword.put(:before_page, &gate_url(&1, opts))
      |> Keyword.put_new(:max_pages, 6)
      |> Keyword.put_new(:max_posts, 100)

    opts.client.fetch_outbox(outbox_url, fetch_opts)
  end

  defp persist_posts(actor_id, posts, store) do
    Enum.each(posts, fn post ->
      langs =
        case Language.detect(post.text) do
          {:ok, lang, _} -> [lang]
          _ -> []
        end

      topics = Content.extract_terms(post.text, hashtags: Map.get(post, :hashtags, []))

      _ =
        store.upsert_post(actor_id, %{
          ap_id: post.ap_id,
          published_at: post.published_at,
          langs: langs,
          topics: topics,
          text: post.text
        })
    end)
  end

  defp gate_url(url, opts) do
    host = Frontier.host_of(url)

    cond do
      not permitted?(url, opts) ->
        {:error, :robots_disallowed}

      not within_budget?(host, opts) ->
        {:error, :budget_exhausted}

      true ->
        case RateLimiter.acquire(host, server: opts.limiter) do
          {:error, :rate_limited, _retry_after} -> {:snooze, @default_snooze_seconds}
          :ok -> :ok
        end
    end
  end

  defp permitted?(_url, %{robots: :ignore}), do: true

  defp permitted?(url, _opts) do
    case Robots.check(url) do
      {:ok, %{allowed: allowed}} -> allowed
      {:error, _} -> false
    end
  end

  defp within_budget?(_host, %{budget: :ignore}), do: true

  defp within_budget?(host, _opts) do
    case CrawlBudget.consume(host) do
      :ok -> true
      _ -> false
    end
  end

  defp opted_out?(ap_id) do
    OptOut.opted_out?(ap_id)
  rescue
    _ -> false
  end

  defp worker_opts(args) do
    %{
      client: module_arg(args, "client", Client),
      store: module_arg(args, "store", EctoStore),
      limiter: RateLimiter,
      client_opts: [],
      robots: atom_arg(args, "robots", :enforce),
      budget: atom_arg(args, "budget", :enforce)
    }
  end

  defp module_arg(args, key, default) do
    case Map.get(args, key) do
      nil -> default
      name -> Module.concat([name])
    end
  end

  defp atom_arg(args, key, default) do
    case Map.get(args, key) do
      "ignore" -> :ignore
      "enforce" -> :enforce
      _ -> default
    end
  end
end
