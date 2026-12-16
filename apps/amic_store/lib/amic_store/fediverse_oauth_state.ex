defmodule AmicStore.FediverseOAuthState do
  @moduledoc """
  Short-lived, single-use OAuth2 CSRF state record for federated sign-in.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "fediverse_oauth_states" do
    field(:state_hash, :binary)
    field(:host, :string)
    field(:return_to, :string)
    field(:expires_at, :utc_datetime)

    timestamps(type: :utc_datetime)
  end

  def changeset(state \\ %__MODULE__{}, attrs) do
    state
    |> cast(attrs, [:state_hash, :host, :return_to, :expires_at])
    |> validate_required([:state_hash, :host, :expires_at])
    |> unique_constraint(:state_hash)
  end
end
