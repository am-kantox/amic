defmodule AmicStore.Repo.Migrations.CreateObanJobs do
  @moduledoc """
  Oban's job tables.

  Oban owns this schema; the migration is copied verbatim from Oban's own
  generated migration so that upgrading Oban later is a matter of running its
  `oban.gen.migration` task rather than hand-patching.
  """
  use Ecto.Migration

  def up do
    Oban.Migration.up(version: 14)
  end

  def down do
    Oban.Migration.down(version: 1)
  end
end
