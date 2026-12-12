defmodule AmicStore.Follow do
  @moduledoc """
  A directed subscription edge.

  Stored directed even though most ranking uses mutual subscriptions, because
  directed data enables the "who follows them but not you" signal — a very
  strong indicator of a missing follow.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "follows" do
    field(:follower_id, :integer)
    field(:followee_id, :integer)
    field(:source, :string, default: "ap")

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(follow \\ %__MODULE__{}, attrs) do
    follow
    |> cast(attrs, [:follower_id, :followee_id, :source])
    |> validate_required([:follower_id, :followee_id])
    |> validate_inclusion(:source, ~w(ap inferred))
    |> unique_constraint([:follower_id, :followee_id])
  end
end
