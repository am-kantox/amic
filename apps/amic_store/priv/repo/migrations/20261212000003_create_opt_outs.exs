defmodule AmicStore.Repo.Migrations.CreateOptOuts do
  @moduledoc """
  Opt-out registry for FEP-7e9f.

  Separate from `actors.opted_out` because an actor may opt out before we have
  ever crawled them, and because the registry must survive a re-crawl that
  rewrites the actor row.
  """
  use Ecto.Migration

  def change do
    create table(:opt_outs) do
      add :ap_id, :text, null: false
      add :reason, :text

      timestamps(type: :utc_datetime)
    end

    create unique_index(:opt_outs, [:ap_id])
  end
end
