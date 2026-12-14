defmodule AmicStore.Repo.Migrations.AddDeferredUrlsSeedNextAttemptIndex do
  use Ecto.Migration

  def change do
    create_if_not_exists(index(:deferred_urls, [:seed, :next_attempt_at]))
  end
end
