defmodule AmicStore.LocalUserNote do
  @moduledoc """
  ActivityPub `Note` authored by a local user.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "local_user_notes" do
    field(:ap_id, :string)
    field(:content, :string)
    field(:in_reply_to, :string)
    field(:published_at, :utc_datetime)

    belongs_to(:user, AmicStore.LocalUser)

    timestamps(type: :utc_datetime)
  end

  def changeset(note \\ %__MODULE__{}, attrs) do
    note
    |> cast(attrs, [:user_id, :ap_id, :content, :in_reply_to, :published_at])
    |> validate_required([:user_id, :ap_id, :content, :published_at])
    |> validate_length(:content, min: 1, max: 2_000)
    |> unique_constraint(:ap_id)
  end
end
