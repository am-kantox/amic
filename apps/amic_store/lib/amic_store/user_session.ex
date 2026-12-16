defmodule AmicStore.UserSession do
  @moduledoc """
  Authenticated browser session for a `LocalUser`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "user_sessions" do
    field(:token_hash, :binary)
    field(:csrf_token, :string)
    field(:expires_at, :utc_datetime)
    field(:last_seen_at, :utc_datetime)

    belongs_to(:user, AmicStore.LocalUser)

    timestamps(type: :utc_datetime)
  end

  def changeset(session \\ %__MODULE__{}, attrs) do
    session
    |> cast(attrs, [:user_id, :token_hash, :csrf_token, :expires_at, :last_seen_at])
    |> validate_required([:user_id, :token_hash, :csrf_token, :expires_at])
    |> unique_constraint(:token_hash)
  end
end
