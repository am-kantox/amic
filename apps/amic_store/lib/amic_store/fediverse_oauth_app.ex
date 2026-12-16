defmodule AmicStore.FediverseOAuthApp do
  @moduledoc """
  Cached dynamic OAuth2 client registration for a remote Fediverse instance.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "fediverse_oauth_apps" do
    field(:host, :string)
    field(:client_id, :string)
    field(:encrypted_client_secret, :binary)
    field(:redirect_uri, :string)
    field(:scopes, :string, default: "read:accounts")

    timestamps(type: :utc_datetime)
  end

  def changeset(app \\ %__MODULE__{}, attrs) do
    app
    |> cast(attrs, [:host, :client_id, :encrypted_client_secret, :redirect_uri, :scopes])
    |> validate_required([:host, :client_id, :encrypted_client_secret, :redirect_uri, :scopes])
    |> unique_constraint([:host, :redirect_uri])
  end
end
