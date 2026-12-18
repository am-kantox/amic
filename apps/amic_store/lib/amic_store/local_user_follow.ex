defmodule AmicStore.LocalUserFollow do
  @moduledoc """
  Follower/following relationship for a local ActivityPub user.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "local_user_follows" do
    field(:direction, :string)
    field(:remote_ap_id, :string)
    field(:state, :string, default: "accepted")
    field(:activity_id, :string)

    belongs_to(:user, AmicStore.LocalUser)

    timestamps(type: :utc_datetime)
  end

  def changeset(follow \\ %__MODULE__{}, attrs) do
    follow
    |> cast(attrs, [:user_id, :direction, :remote_ap_id, :state, :activity_id])
    |> validate_required([:user_id, :direction, :remote_ap_id, :state])
    |> validate_inclusion(:direction, ~W(follower following))
    |> validate_inclusion(:state, ~W(pending accepted))
    |> unique_constraint([:user_id, :direction, :remote_ap_id])
  end
end
