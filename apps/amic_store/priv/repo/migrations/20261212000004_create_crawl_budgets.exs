defmodule AmicStore.Repo.Migrations.CreateCrawlBudgets do
  @moduledoc """
  Per-host daily request budgets, so politeness survives a crawl restart.
  """
  use Ecto.Migration

  def change do
    create table(:crawl_budgets) do
      add :host, :text, null: false
      add :day, :date, null: false
      add :count, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create unique_index(:crawl_budgets, [:host, :day])
    create index(:crawl_budgets, [:day])
  end
end
