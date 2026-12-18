defmodule AmicStore.Repo.Migrations.AddActorSummaryLangs do
  use Ecto.Migration

  # Per-language summaries for multilingual accounts: `%{"en" => "...", "ru" => "..."}`.
  # `actors.content_summary` keeps the dominant-language summary so existing
  # readers (e.g. `PublicGraph.describe_inclination/4`) need no change.
  def change do
    alter table(:actors) do
      add(:summary_langs, :map)
    end
  end
end
