defmodule AmicCrawl.Worker.BuildProfile do
  @moduledoc """
  Oban worker that computes an actor's semantic profile from their stored posts.

  Runs after `CrawlActor` has persisted the actor. Kept separate rather than
  folded into the crawl worker because:

    * profiling is CPU work, crawling is network work — they scale differently;
    * a profile can be recomputed without re-crawling, which matters when the
      topic lexicon changes;
    * a failure in profiling must not fail the crawl.

  ## Pipeline

      1. load the actor's stored posts (derived features only — never bodies)
      2. build a profile with `AmicNlp.Profile`
      3. replace the actor's `actor_topics` rows

  ## Privacy

  Posts are stored as `content_hash` + topics + langs. Profiling therefore works
  from derived features, not from retained text.
  """

  use Oban.Worker, max_attempts: 3, unique: [period: 300, fields: [:args]]

  import Ecto.Query

  alias AmicCrawl.Store.Ecto, as: EctoStore
  alias AmicStore.{Actor, ActorTopic, Post, Repo}

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"ap_id" => ap_id} = args}) do
    extra_topics = Map.get(args, "extra_topics", [])

    case Repo.get_by(Actor, ap_id: ap_id) do
      nil ->
        # Nothing to profile; not an error worth retrying.
        {:cancel, :actor_not_found}

      actor ->
        posts = load_posts(actor.id)
        topics = aggregate_topics(posts, extra_topics)
        langs = aggregate_langs(posts)

        with :ok <- EctoStore.upsert_topics(ap_id, topics),
             :ok <- maybe_update_langs(actor, langs) do
          Logger.info(
            "amic: profiled #{ap_id} " <>
              "(#{map_size(topics)} topics, #{length(langs)} langs)"
          )

          :ok
        end
    end
  end

  @doc """
  Build an Oban changeset for profiling `ap_id`.
  """
  @spec new_job(String.t(), keyword()) :: Oban.Job.changeset()
  def new_job(ap_id, opts \\ []) do
    args =
      case Keyword.get(opts, :extra_topics) do
        topics when is_list(topics) and topics != [] ->
          %{"ap_id" => ap_id, "extra_topics" => topics}

        _ ->
          %{"ap_id" => ap_id}
      end

    job_opts = Keyword.take(opts, [:queue, :scheduled_at, :max_attempts, :unique])
    new(args, job_opts)
  end

  @max_posts 100

  defp load_posts(actor_id) do
    Repo.all(
      from(p in Post,
        where: p.actor_id == ^actor_id,
        order_by: [desc_nulls_last: p.published_at, desc: p.id],
        limit: @max_posts,
        select: %{topics: p.topics, langs: p.langs, published_at: p.published_at}
      )
    )
  end

  defp aggregate_topics(posts, extra_topics) do
    {corpus_df, corpus_size} = corpus_stats(posts)

    AmicNlp.Content.build_profile(posts,
      max_posts: @max_posts,
      extra_topics: extra_topics,
      corpus_df: corpus_df,
      corpus_size: corpus_size
    )
  end

  defp corpus_stats([]), do: {%{}, 0}

  defp corpus_stats(posts) do
    candidate_terms =
      posts
      |> Enum.flat_map(&(&1.topics || []))
      |> Enum.uniq()

    corpus_size =
      Repo.one(from(t in ActorTopic, select: count(t.actor_id, :distinct))) || 0

    if corpus_size < 10 or candidate_terms == [] do
      {%{}, corpus_size}
    else
      df =
        Map.new(
          Repo.all(
            from(t in ActorTopic,
              where: t.topic in ^candidate_terms,
              group_by: t.topic,
              select: {t.topic, count(t.actor_id, :distinct)}
            )
          )
        )

      {df, corpus_size}
    end
  end

  defp aggregate_langs(posts) do
    posts
    |> Enum.flat_map(&(&1.langs || []))
    |> Enum.frequencies()
    |> Enum.sort_by(fn {lang, count} -> {-count, lang} end)
    |> Enum.map(fn {lang, _count} -> lang end)
  end

  defp maybe_update_langs(_actor, []), do: :ok

  defp maybe_update_langs(actor, langs) do
    merged = Enum.uniq(langs ++ (actor.langs || []))

    actor
    |> Actor.changeset(%{langs: merged})
    |> Repo.update()
    |> case do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
