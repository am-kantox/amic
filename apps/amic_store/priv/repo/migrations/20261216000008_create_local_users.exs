defmodule AmicStore.Repo.Migrations.CreateLocalUsers do
  use Ecto.Migration

  def change do
    create table(:local_users) do
      add :username, :string, null: false
      add :display_name, :string
      add :bio, :text
      add :password_hash, :string, null: false
      add :role, :string, null: false, default: "user"
      add :status, :string, null: false, default: "pending"
      add :registration_note, :text
      add :approved_by_id, references(:local_users, on_delete: :nilify_all)
      add :approved_at, :utc_datetime
      add :public_key_pem, :text, null: false
      add :encrypted_private_key, :binary, null: false
      add :discoverable, :boolean, null: false, default: true
      add :preferences, :map, null: false, default: %{}

      timestamps(type: :utc_datetime)
    end

    create unique_index(:local_users, ["lower(username)"], name: :local_users_lower_username_index)
    create index(:local_users, [:status])

    create table(:invite_codes) do
      add :code, :string, null: false
      add :created_by_id, references(:local_users, on_delete: :nilify_all)
      add :max_uses, :integer, null: false, default: 1
      add :uses_count, :integer, null: false, default: 0
      add :note, :string
      add :expires_at, :utc_datetime
      add :revoked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:invite_codes, [:code])

    alter table(:local_users) do
      add :invite_code_id, references(:invite_codes, on_delete: :nilify_all)
    end

    create table(:user_sessions) do
      add :user_id, references(:local_users, on_delete: :delete_all), null: false
      add :token_hash, :binary, null: false
      add :csrf_token, :string, null: false
      add :expires_at, :utc_datetime, null: false
      add :last_seen_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_sessions, [:token_hash])
    create index(:user_sessions, [:user_id])
    create index(:user_sessions, [:expires_at])

    create table(:user_history) do
      add :user_id, references(:local_users, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      add :query, :string, null: false
      add :metadata, :map, null: false, default: %{}

      timestamps(type: :utc_datetime)
    end

    create index(:user_history, [:user_id, :kind, :inserted_at])

    create table(:local_user_follows) do
      add :user_id, references(:local_users, on_delete: :delete_all), null: false
      add :direction, :string, null: false
      add :remote_ap_id, :string, null: false
      add :state, :string, null: false, default: "accepted"
      add :activity_id, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:local_user_follows, [:user_id, :direction, :remote_ap_id])
    create index(:local_user_follows, [:user_id, :direction, :state])

    create table(:local_user_notes) do
      add :user_id, references(:local_users, on_delete: :delete_all), null: false
      add :ap_id, :string, null: false
      add :content, :text, null: false
      add :in_reply_to, :string
      add :published_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:local_user_notes, [:ap_id])
    create index(:local_user_notes, [:user_id, :published_at])
  end
end
