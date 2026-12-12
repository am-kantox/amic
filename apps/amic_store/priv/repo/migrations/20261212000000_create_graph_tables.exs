defmodule AmicStore.Repo.Migrations.CreateGraphTables do
  use Ecto.Migration

  def change do
    create table(:actors) do
      add :ap_id, :text, null: false
      add :host, :text, null: false
      add :preferred_username, :text
      add :display_name, :text
      add :langs, {:array, :text}, null: false, default: []
      add :discoverable, :boolean, null: false, default: true
      add :opted_out, :boolean, null: false, default: false
      add :active, :boolean, null: false, default: true
      add :indexed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:actors, [:ap_id])
    create index(:actors, [:host])
    create index(:actors, [:opted_out])

    create table(:follows) do
      add :follower_id, references(:actors, on_delete: :delete_all), null: false
      add :followee_id, references(:actors, on_delete: :delete_all), null: false
      add :source, :text, null: false, default: "ap"

      timestamps(type: :utc_datetime)
    end

    create unique_index(:follows, [:follower_id, :followee_id])
    create index(:follows, [:followee_id])
  end
end
