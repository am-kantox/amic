defmodule AmicStore.Release do
  @moduledoc """
  Database migrations for a Mix release, without starting the HTTP listener
  or job workers before their schema exists.
  """

  @spec migrate() :: :ok
  def migrate do
    Application.load(:amic_store)

    {:ok, _, _} =
      Ecto.Migrator.with_repo(AmicStore.Repo, fn repo ->
        Ecto.Migrator.run(repo, :up, all: true)
      end)

    :ok
  end
end
