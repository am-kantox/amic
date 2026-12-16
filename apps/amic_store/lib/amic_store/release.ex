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

  @doc """
  Bootstrap an active admin account from a Mix release:

      bin/amic eval 'AmicStore.Release.create_admin("alice", "a-strong-password")'
  """
  @spec create_admin(String.t(), String.t()) :: {:ok, AmicStore.LocalUser.t()} | {:error, term()}
  def create_admin(username, password) do
    Application.load(:amic_store)

    {:ok, result, _} =
      Ecto.Migrator.with_repo(AmicStore.Repo, fn _repo ->
        AmicStore.Accounts.create_admin(username, password)
      end)

    result
  end
end
