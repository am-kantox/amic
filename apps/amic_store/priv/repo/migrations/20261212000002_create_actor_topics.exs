defmodule AmicStore.Repo.Migrations.CreateActorTopics do
  @moduledoc """
  Semantic layer: actor topic vectors and post-derived features.

  Per the polite-data policy, `posts` stores a `content_hash` and derived
  topics, never the post body. Re-embedding therefore requires a re-crawl,
  which is the accepted trade for not retaining user text.

  `actor_topics` is a plain adjacency table rather than a pgvector column:
  topics are a small, curated, interpretable set (see `AmicNlp.Topic`), so a
  sparse table is both simpler and faster to join than a dense vector. A
  pgvector column becomes worthwhile only if a real embedding model replaces
  the lexicon, at which point `actors.summary_embedding` is the place for it.
  """
  use Ecto.Migration

  def change do
    create table(:actor_topics) do
      add :actor_id, references(:actors, on_delete: :delete_all), null: false
      add :topic, :text, null: false
      add :weight, :float, null: false, default: 0.0

      timestamps(type: :utc_datetime)
    end

    create unique_index(:actor_topics, [:actor_id, :topic])
    create index(:actor_topics, [:topic])

    create table(:posts) do
      add :actor_id, references(:actors, on_delete: :delete_all), null: false
      add :ap_id, :text, null: false
      add :published_at, :utc_datetime
      add :langs, {:array, :text}, null: false, default: []
      add :topics, {:array, :text}, null: false, default: []
      add :content_hash, :text, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:posts, [:ap_id])
    create index(:posts, [:actor_id])
    create index(:posts, [:published_at])
  end
end
