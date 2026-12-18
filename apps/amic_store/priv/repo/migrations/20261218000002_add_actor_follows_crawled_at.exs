defmodule AmicStore.Repo.Migrations.AddActorFollowsCrawledAt do
  use Ecto.Migration

  # Timestamp of when an actor's `following` collection was last crawled (or
  # self-imported). Kept distinct from `indexed_at`, which is also set when an
  # actor is only profiled (`ProfileActor`) or visited at `depth == max_depth`
  # without expanding its follows.
  def up do
    alter table(:actors) do
      add(:follows_crawled_at, :utc_datetime)
    end

    create(index(:actors, [:follows_crawled_at]))

    # Backfill actors whose follows were already crawled before this column existed.
    execute("""
    UPDATE actors
    SET follows_crawled_at = indexed_at
    WHERE indexed_at IS NOT NULL
      AND id IN (SELECT DISTINCT follower_id FROM follows)
    """)
  end

  def down do
    drop(index(:actors, [:follows_crawled_at]))

    alter table(:actors) do
      remove(:follows_crawled_at)
    end
  end
end
