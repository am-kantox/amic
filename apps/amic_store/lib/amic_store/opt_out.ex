defmodule AmicStore.OptOut do
  @moduledoc """
  The opt-out registry required by FEP-7e9f.

  An actor that opts out must vanish from **all** suggestions, including those
  generated for other people. This is a first-class table rather than a flag on
  `actors`, because:

    * an actor may opt out before we have ever crawled them, so there may be no
      `actors` row to flag;
    * the registry must survive a re-crawl that rewrites the actor row;
    * "was this actor crawled?" and "may we suggest this actor?" are different
      questions and deserve different storage.

  `AmicCore.Graph.suggestable?/2` remains the single place exclusion is enforced
  at query time; `GraphLoader` marks opted-out actors from this table when it
  builds the graph.
  """

  import Ecto.Query

  alias AmicStore.{OptOutEntry, Repo}

  @doc """
  Record an opt-out for `ap_id`.

  Idempotent: opting out twice is not an error.
  """
  @spec register(String.t()) :: :ok | {:error, term()}
  def register(ap_id) when is_binary(ap_id) do
    %OptOutEntry{}
    |> OptOutEntry.changeset(%{ap_id: ap_id})
    |> Repo.insert(on_conflict: :nothing)
    |> case do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Whether `ap_id` has opted out.
  """
  @spec opted_out?(String.t()) :: boolean()
  def opted_out?(ap_id) when is_binary(ap_id) do
    Repo.exists?(from(o in OptOutEntry, where: o.ap_id == ^ap_id))
  end

  @doc """
  All opted-out actor ids.
  """
  @spec all() :: [String.t()]
  def all do
    Repo.all(from(o in OptOutEntry, select: o.ap_id))
  end

  @doc """
  Reverse an opt-out. Provided for completeness; an aggregator is not obliged to
  offer it, and doing so must never be a precondition of honouring the opt-out.
  """
  @spec revoke(String.t()) :: :ok
  def revoke(ap_id) when is_binary(ap_id) do
    Repo.delete_all(from(o in OptOutEntry, where: o.ap_id == ^ap_id))
    :ok
  end
end
