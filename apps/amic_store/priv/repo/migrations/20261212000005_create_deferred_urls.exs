defmodule AmicStore.Repo.Migrations.CreateDeferredUrls do
  @moduledoc """
  Deferred crawl URLs, so a crawl can resume rather than lose work.

  A crawl defers URLs when a host is rate limited or over budget. Without
  persistence that work is forgotten, and a large crawl never finishes — it just
  repeatedly reaches the same wall.
  """
  use Ecto.Migration

  def change do
    create table(:deferred_urls) do
      add :url, :text, null: false
      add :seed, :text, null: false
      add :depth, :integer, null: false, default: 0
      add :reason, :text, null: false, default: "rate_limited"
      add :attempts, :integer, null: false, default: 0
      add :next_attempt_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:deferred_urls, [:url, :seed])
    create index(:deferred_urls, [:seed])
    create index(:deferred_urls, [:next_attempt_at])
  end
end
