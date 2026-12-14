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
  alias AmicStore.{Actor, Post, Repo}

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"ap_id" => ap_id}}) do
    case Repo.get_by(Actor, ap_id: ap_id) do
      nil ->
        # Nothing to profile; not an error worth retrying.
        {:cancel, :actor_not_found}

      actor ->
        posts = load_posts(actor.id)
        topics = aggregate_topics(posts)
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
    opts = Keyword.take(opts, [:queue, :scheduled_at, :max_attempts, :unique])
    new(%{"ap_id" => ap_id}, opts)
  end

  defp load_posts(actor_id) do
    Repo.all(
      from(p in Post,
        where: p.actor_id == ^actor_id,
        select: %{topics: p.topics, langs: p.langs, published_at: p.published_at}
      )
    )
  end

  defp aggregate_topics(posts) do
    counts =
      Enum.reduce(posts, %{}, fn post, acc ->
        Enum.reduce(post.topics || [], acc, fn topic, inner ->
          Map.update(inner, topic, 1.0, &(&1 + 1.0))
        end)
      end)

    damped = Map.new(counts, fn {topic, c} -> {topic, :math.log(1.0 + c)} end)
    norm = :math.sqrt(Enum.reduce(damped, 0.0, fn {_, w}, acc -> acc + w * w end))

    if norm <= 0.0 do
      %{}
    else
      Map.new(damped, fn {topic, w} -> {topic, w / norm} end)
    end
  end

  defp aggregate_langs(posts) do
    posts
    |> Enum.flat_map(&(&1.langs || []))
    |> Enum.frequencies()
    |> Enum.sort_by(fn {lang, count} -> {-count, lang} end)
    |> Enum.map(&elem(&1, 0))
  end

  defp maybe_update_langs(_actor, []), do: :ok

  defp maybe_update_langs(actor, langs) do
    merged = Enum.uniq((actor.langs || []) ++ langs)

    actor
    |> Actor.changeset(%{langs: merged})
    |> Repo.update()
    |> case do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
