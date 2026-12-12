defmodule AmicCrawl.Store.Ecto do
  @moduledoc """
  Production `AmicCrawl.Store` backed by Postgres via `AmicStore.Repo`.

  Every write is idempotent (`on_conflict: :nothing` for inserts, update for
  existing rows), because re-crawling an actor is a normal occurrence rather
  than an error.
  """

  @behaviour AmicCrawl.Store

  alias AmicCrawl.Frontier
  alias AmicStore.{Actor, Follow, Repo}

  @impl true
  def upsert_actor(doc) do
    attrs = %{
      ap_id: doc.id,
      host: Frontier.host_of(doc.id),
      preferred_username: doc.preferred_username,
      display_name: doc.name,
      langs: doc.langs,
      discoverable: doc.discoverable,
      indexed_at: DateTime.utc_now() |> DateTime.truncate(:second)
    }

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
        existing
        |> Actor.changeset(attrs)
        |> Repo.update()
        |> case do
          {:ok, _} -> :ok
          {:error, reason} -> {:error, reason}
        end
    end
  end

  @impl true
  def insert_follow(follower_ap_id, followee_ap_id) do
    with {:ok, follower_id} <- ensure_actor(follower_ap_id),
         {:ok, followee_id} <- ensure_actor(followee_ap_id) do
      %Follow{}
      |> Follow.changeset(%{follower_id: follower_id, followee_id: followee_id})
      |> Repo.insert(on_conflict: :nothing)
      |> case do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp ensure_actor(ap_id) do
    case Repo.get_by(Actor, ap_id: ap_id) do
      %Actor{id: id} ->
        {:ok, id}

      nil ->
        %Actor{}
        |> Actor.changeset(%{ap_id: ap_id, host: Frontier.host_of(ap_id)})
        |> Repo.insert(on_conflict: :nothing)
        |> case do
          {:ok, %Actor{id: id}} -> {:ok, id}
          {:error, reason} -> {:error, reason}
        end
    end
  end
end
