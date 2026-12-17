defmodule AmicStore.Repo.Migrations.AddLiveSelfImport do
  use Ecto.Migration

  def change do
    alter table(:local_users) do
      add :self_import_enabled, :boolean, null: false, default: false
      add :encrypted_oauth_token, :binary
      add :last_self_import_at, :utc_datetime
      add :last_self_import_error, :string
    end

    create index(:local_users, [:self_import_enabled, :last_self_import_at])
  end
end
