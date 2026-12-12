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
  alias AmicNlp.Profile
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
        profile = Profile.build(posts)

        case EctoStore.upsert_topics(ap_id, profile.topics) do
          :ok ->
            Logger.info(
              "amic: profiled #{ap_id} " <>
                "(#{map_size(profile.topics)} topics, #{length(profile.langs)} langs)"
            )

            :ok

          {:error, reason} ->
            {:error, reason}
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

  # Posts are stored as derived features; reconstruct the shape Profile expects.
  defp load_posts(actor_id) do
    Repo.all(
      from(p in Post,
        where: p.actor_id == ^actor_id,
        select: %{topics: p.topics, langs: p.langs, published_at: p.published_at}
      )
    )
    |> Enum.map(fn post ->
      %{
        # The topic list is joined back into pseudo-text so Profile's lexicon
        # extraction is a no-op and the stored weights are preserved.
        text: Enum.join(post.topics, " "),
        published_at: post.published_at
      }
    end)
  end
end
