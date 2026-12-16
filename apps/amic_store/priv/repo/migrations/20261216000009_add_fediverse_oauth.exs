defmodule AmicStore.Repo.Migrations.AddFediverseOauth do
  use Ecto.Migration

  def change do
    alter table(:local_users) do
      add :auth_provider, :string, null: false, default: "local"
      add :external_ap_id, :string
      add :external_host, :string
      add :external_handle, :string
    end

    create unique_index(:local_users, [:external_ap_id],
             where: "external_ap_id IS NOT NULL",
             name: :local_users_external_ap_id_index
           )

    create table(:fediverse_oauth_apps) do
      add :host, :string, null: false
      add :client_id, :string, null: false
      add :encrypted_client_secret, :binary, null: false
      add :redirect_uri, :string, null: false
      add :scopes, :string, null: false, default: "read:accounts"

      timestamps(type: :utc_datetime)
    end

    create unique_index(:fediverse_oauth_apps, [:host, :redirect_uri])

    create table(:fediverse_oauth_states) do
      add :state_hash, :binary, null: false
      add :host, :string, null: false
      add :return_to, :string
      add :expires_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:fediverse_oauth_states, [:state_hash])
    create index(:fediverse_oauth_states, [:expires_at])
  end
end
