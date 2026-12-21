defmodule AmicCrawl.Store.Ecto do
  @moduledoc """
  Production `AmicCrawl.Store` backed by Postgres via `AmicStore.Repo`.

  Every write is idempotent (`on_conflict: :nothing` for inserts, update for
  existing rows), because re-crawling an actor is a normal occurrence rather
  than an error.

  ## Semantic layer

  `upsert_topics/2` replaces an actor's topic rows wholesale. Replacing rather
  than merging is deliberate: a re-crawl produces a fresh profile, and stale
  topics from an old post would otherwise linger forever.
  """

  @behaviour AmicCrawl.Store

  import Ecto.Query

  alias AmicCrawl.Frontier
  alias AmicStore.{Actor, ActorTopic, DeferredQueue, Follow, Post, Repo}

  @impl true
  def defer_url(url, seed, opts), do: DeferredQueue.push(url, seed, opts)

  @impl true
  def due_urls(seed, opts), do: DeferredQueue.due(seed, opts)

  @impl true
  def resolve_url(url, seed), do: DeferredQueue.resolve(url, seed)

  @impl true
  def upsert_actor(doc) do
    opted_out = Map.get(doc, :opted_out, false)

    attrs = %{
      ap_id: doc.id,
      host: Frontier.host_of(doc.id),
      preferred_username: doc.preferred_username,
      display_name: doc.name,
      langs: doc.langs,
      discoverable: doc.discoverable,
      opted_out: opted_out,
      indexed_at: DateTime.truncate(DateTime.utc_now(), :second)
    }

    if opted_out do
      AmicStore.OptOut.register(doc.id)
    end

    case Repo.get_by(Actor, ap_id: doc.id) do
      nil ->
        %Actor{}
        |> Actor.changeset(attrs)
        |> Repo.insert(on_conflict: :nothing)
        |> case do
          {:ok, _} -> :ok
          {:error, reason} -> {:error, reason}
        end

      existing ->
        merged_langs = Enum.uniq((doc.langs || []) ++ (existing.langs || []))

        existing
        |> Actor.changeset(Map.put(attrs, :langs, merged_langs))
        |> Repo.update()
        |> case do
          {:ok, _} -> :ok
          {:error, reason} -> {:error, reason}
        end
    end
  end

  @impl true
  def insert_follow(follower_ap_id, followee_ap_id) do
    with {:ok, follower_id, follower_circle} <- ensure_actor_with_circle(follower_ap_id),
         {:ok, followee_id, followee_circle} <- ensure_actor_with_circle(followee_ap_id) do
      %Follow{}
      |> Follow.changeset(%{follower_id: follower_id, followee_id: followee_id})
      |> Repo.insert(on_conflict: :nothing)
      |> case do
        {:ok, _} ->
          maybe_promote_followee_circle(followee_id, follower_circle, followee_circle)
          :ok

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @impl true
  def mark_follows_crawled(ap_id) when is_binary(ap_id) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    Repo.update_all(from(a in Actor, where: a.ap_id == ^ap_id),
      set: [follows_crawled_at: now, follows_attempted_at: now]
    )

    :ok
  end

  @impl true
  def mark_follows_attempted(ap_id) when is_binary(ap_id) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    Repo.update_all(from(a in Actor, where: a.ap_id == ^ap_id),
      set: [follows_attempted_at: now]
    )

    :ok
  end

  @impl true
  def mark_profile_attempted(ap_id) when is_binary(ap_id) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    Repo.update_all(from(a in Actor, where: a.ap_id == ^ap_id),
      set: [profile_attempted_at: now]
    )

    :ok
  end

  @impl true
  def set_crawl_circle(ap_id, circle)
      when is_binary(ap_id) and is_integer(circle) and circle >= 0 do
    with {:ok, actor_id, current} <- ensure_actor_with_circle(ap_id) do
      if is_nil(current) or current > circle do
        _ =
          Repo.query(
            """
            UPDATE actors
            SET crawl_circle = LEAST(COALESCE(crawl_circle, $1), $1)
            WHERE id = $2
            """,
            [circle, actor_id]
          )

        propagate_circles_from(actor_id, circle)
      end

      :ok
    end
  end

  defp maybe_promote_followee_circle(_followee_id, nil, _followee_circle), do: :ok

  defp maybe_promote_followee_circle(followee_id, follower_circle, followee_circle) do
    next_circle = follower_circle + 1

    if is_nil(followee_circle) or followee_circle > next_circle do
      _ =
        Repo.query(
          """
          UPDATE actors
          SET crawl_circle = LEAST(COALESCE(crawl_circle, $1), $1)
          WHERE id = $2
          """,
          [next_circle, followee_id]
        )
    end

    :ok
  end

  # When an actor becomes a root (circle 0), promote its already-known 1st and
  # 2nd circles so their follow crawls and content summaries jump ahead of
  # deeper background circles.
  defp propagate_circles_from(actor_id, 0) do
    _ =
      Repo.query(
        """
        UPDATE actors AS target
        SET crawl_circle = LEAST(COALESCE(target.crawl_circle, 1), 1)
        FROM follows f
        WHERE f.follower_id = $1
          AND f.followee_id = target.id
          AND (target.crawl_circle IS NULL OR target.crawl_circle > 1)
        """,
        [actor_id]
      )

    _ =
      Repo.query(
        """
        UPDATE actors AS target
        SET crawl_circle = LEAST(COALESCE(target.crawl_circle, 2), 2)
        FROM follows f1
        JOIN follows f2 ON f2.follower_id = f1.followee_id
        WHERE f1.follower_id = $1
          AND f2.followee_id = target.id
          AND (target.crawl_circle IS NULL OR target.crawl_circle > 2)
        """,
        [actor_id]
      )

    :ok
  end

  defp propagate_circles_from(_actor_id, _circle), do: :ok

  @doc """
  Replace an actor's topic vector.

  `topics` is a `%{topic => weight}` map as produced by `AmicNlp.Topic`.
  """
  @spec upsert_topics(String.t(), %{String.t() => float()}) :: :ok | {:error, term()}
  def upsert_topics(ap_id, %{} = topics) do
    with {:ok, actor_id} <- ensure_actor(ap_id) do
      case Repo.transaction(fn ->
             Repo.delete_all(from(t in ActorTopic, where: t.actor_id == ^actor_id))

             Enum.each(topics, fn {topic, weight} ->
               %ActorTopic{}
               |> ActorTopic.changeset(%{actor_id: actor_id, topic: topic, weight: weight})
               |> Repo.insert(on_conflict: :nothing)
             end)
           end) do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc """
  Store an actor's LLM-generated content summary and timestamp.

  `summaries` is the per-language map (`%{lang => summary}`) for multilingual
  accounts; pass `%{}` when only one summary was produced. `content_summary`
  always holds the dominant language's summary.
  """
  @spec update_content_summary(String.t(), String.t(), map()) :: :ok | {:error, term()}
  def update_content_summary(ap_id, summary, summaries \\ %{})

  def update_content_summary(ap_id, summary, %{} = summaries)
      when is_binary(ap_id) and is_binary(summary) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    case Repo.get_by(Actor, ap_id: ap_id) do
      nil ->
        {:error, :actor_not_found}

      actor ->
        attrs =
          if map_size(summaries) > 0 do
            %{
              content_summary: summary,
              summary_updated_at: now,
              profile_attempted_at: now,
              summary_langs: summaries
            }
          else
            %{content_summary: summary, summary_updated_at: now, profile_attempted_at: now}
          end

        actor
        |> Actor.changeset(attrs)
        |> Repo.update()
        |> case do
          {:ok, _} -> :ok
          {:error, reason} -> {:error, reason}
        end
    end
  end

  @doc """
  Read an actor's persisted content summary, its per-language map, and the
  timestamp it was generated at.

  Returns `{:ok, %{summary: String.t(), summaries: map(), summary_updated_at: DateTime.t() | nil}}`
  or `{:error, :not_found}`.
  """
  @spec get_content_summary(String.t()) :: {:ok, map()} | {:error, :not_found}
  def get_content_summary(ap_id) when is_binary(ap_id) do
    case Repo.get_by(Actor, ap_id: ap_id) do
      nil ->
        {:error, :not_found}

      actor ->
        {:ok,
         %{
           summary: actor.content_summary,
           summaries: actor.summary_langs || %{},
           summary_updated_at: actor.summary_updated_at
         }}
    end
  end

  @doc """
  Record a post's derived features.

  The body is hashed and discarded — `content_hash` is all that is retained.
  """
  @spec upsert_post(String.t(), map()) :: :ok | {:error, term()}
  def upsert_post(actor_ap_id, post) do
    with {:ok, actor_id} <- ensure_actor(actor_ap_id) do
      attrs = %{
        actor_id: actor_id,
        ap_id: post.ap_id,
        published_at: Map.get(post, :published_at),
        langs: Map.get(post, :langs, []),
        topics: Map.get(post, :topics, []),
        content_hash: Post.hash(Map.get(post, :text, ""))
      }

      %Post{}
      |> Post.changeset(attrs)
      |> Repo.insert(on_conflict: :nothing)
      |> case do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp ensure_actor(ap_id) do
    case ensure_actor_with_circle(ap_id) do
      {:ok, id, _circle} -> {:ok, id}
      {:error, reason} -> {:error, reason}
    end
  end

  defp ensure_actor_with_circle(ap_id) do
    case Repo.get_by(Actor, ap_id: ap_id) do
      %Actor{id: id, crawl_circle: circle} when not is_nil(id) ->
        {:ok, id, circle}

      nil ->
        %Actor{}
        |> Actor.changeset(%{ap_id: ap_id, host: Frontier.host_of(ap_id)})
        |> Repo.insert(on_conflict: :nothing)
        |> case do
          {:ok, %Actor{id: id, crawl_circle: circle}} when not is_nil(id) ->
            {:ok, id, circle}

          {:ok, %Actor{id: nil}} ->
            # Concurrent insert won the race; re-fetch the persisted row.
            case Repo.get_by(Actor, ap_id: ap_id) do
              %Actor{id: id, crawl_circle: circle} -> {:ok, id, circle}
              nil -> {:error, :actor_not_found}
            end

          {:error, reason} ->
            {:error, reason}
        end
    end
  end
end
