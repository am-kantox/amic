defmodule Mix.Tasks.Amic.CreateAdmin do
  @shortdoc "Create an active Amic admin account"
  @moduledoc """
  Creates an active admin user on the local Amic Fediverse node.

      mix amic.create_admin <username> <password>
  """

  use Mix.Task

  @impl Mix.Task
  def run([username, password]) do
    Mix.Task.run("app.start")

    case AmicStore.Accounts.create_admin(username, password) do
      {:ok, user} ->
        Mix.shell().info("Created active admin account: #{user.username} (id=#{user.id})")

      {:error, :invalid_password} ->
        Mix.raise("Password must be at least 10 characters long.")

      {:error, changeset} ->
        Mix.raise("Could not create admin: #{inspect(changeset.errors)}")
    end
  end

  def run(_) do
    Mix.raise("Usage: mix amic.create_admin <username> <password>")
  end
end
