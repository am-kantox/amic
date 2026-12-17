defmodule AmicStore.Repo.Migrations.AddActorContentSummary do
  use Ecto.Migration

  def change do
    alter table(:actors) do
      add(:content_summary, :text)
      add(:summary_updated_at, :utc_datetime)
    end
  end
end
