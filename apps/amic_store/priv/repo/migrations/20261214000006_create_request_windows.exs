defmodule AmicStore.Repo.Migrations.CreateRequestWindows do
  @moduledoc """
  Shared request windows, so the hourly limit holds across nodes.

  ETS-backed windows are per-node, which multiplies the effective limit by the
  node count. This table makes the window genuinely shared.
  """
  use Ecto.Migration

  def change do
    create table(:request_windows) do
      add :key, :text, null: false
      add :expires_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:request_windows, [:key])
    create index(:request_windows, [:expires_at])
  end
end
