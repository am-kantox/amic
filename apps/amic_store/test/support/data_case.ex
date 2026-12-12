defmodule AmicStore.DataCase do
  @moduledoc """
  Test case for anything that touches the database.

  Wraps each test in a transaction that is rolled back afterwards, so tests are
  isolated from one another.

  Tests run non-async: the sandbox owner is shared across the test process, and
  concurrent owners would each hold their own connection to the same database.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      alias AmicStore.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import AmicStore.DataCase
    end
  end

  setup _tags do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(AmicStore.Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    :ok
  end

  @doc """
  Translate changeset errors into a plain map of `%{field => [message]}`.
  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
