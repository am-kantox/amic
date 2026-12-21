defmodule AmicStore.Repo.Migrations.AddActorCrawlCircleAndAttempts do
  use Ecto.Migration

  # Track each actor's minimum hop distance from a direct crawl request or
  # federated user (`crawl_circle`: 0 = direct request/user, 1 = first circle,
  # 2 = second circle, ...) so background crawls and content profiling proceed
  # strictly breadth-first instead of wandering depth-first.
  #
  # `profile_attempted_at` and `follows_attempted_at` record when a background
  # worker last attempted an actor (even when its outbox was empty, private, or
  # unreachable) so dead/empty accounts enter a cooldown instead of starving
  # reachable accounts in the same circle.
  def up do
    alter table(:actors) do
      add(:crawl_circle, :integer)
      add(:profile_attempted_at, :utc_datetime)
      add(:follows_attempted_at, :utc_datetime)
    end

    create(index(:actors, [:crawl_circle]))
    create(index(:actors, [:profile_attempted_at]))
    create(index(:actors, [:follows_attempted_at]))

    # 1. Federated local users are circle 0 roots.
    execute("""
    UPDATE actors
    SET crawl_circle = 0
    WHERE ap_id IN (
      SELECT external_ap_id
      FROM local_users
      WHERE external_ap_id IS NOT NULL
    )
    """)

    # 2. Any already-crawled actor that is not followed by a circle 0 root was
    #    itself a direct crawl root.
    execute("""
    UPDATE actors
    SET crawl_circle = 0
    WHERE crawl_circle IS NULL
      AND follows_crawled_at IS NOT NULL
      AND id NOT IN (
        SELECT f.followee_id
        FROM follows f
        JOIN actors src ON src.id = f.follower_id
        WHERE src.crawl_circle = 0
      )
    """)

    # 3. Propagate circles 1, 2, 3 breadth-first from existing follow edges.
    execute("""
    UPDATE actors AS target
    SET crawl_circle = 1
    FROM follows f
    JOIN actors src ON src.id = f.follower_id
    WHERE f.followee_id = target.id
      AND src.crawl_circle = 0
      AND target.crawl_circle IS NULL
    """)

    execute("""
    UPDATE actors AS target
    SET crawl_circle = 2
    FROM follows f
    JOIN actors src ON src.id = f.follower_id
    WHERE f.followee_id = target.id
      AND src.crawl_circle = 1
      AND target.crawl_circle IS NULL
    """)

    execute("""
    UPDATE actors AS target
    SET crawl_circle = 3
    FROM follows f
    JOIN actors src ON src.id = f.follower_id
    WHERE f.followee_id = target.id
      AND src.crawl_circle = 2
      AND target.crawl_circle IS NULL
    """)

    # 4. Backfill attempt timestamps from existing crawl/summary timestamps.
    execute("""
    UPDATE actors
    SET profile_attempted_at = summary_updated_at
    WHERE summary_updated_at IS NOT NULL
    """)

    execute("""
    UPDATE actors
    SET follows_attempted_at = follows_crawled_at
    WHERE follows_crawled_at IS NOT NULL
    """)
  end

  def down do
    drop(index(:actors, [:follows_attempted_at]))
    drop(index(:actors, [:profile_attempted_at]))
    drop(index(:actors, [:crawl_circle]))

    alter table(:actors) do
      remove(:follows_attempted_at)
      remove(:profile_attempted_at)
      remove(:crawl_circle)
    end
  end
end
