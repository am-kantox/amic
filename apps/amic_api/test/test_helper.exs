alias AmicStore.Repo

# Share the store's DataCase so API tests can use the sandbox.
Code.require_file("../../amic_store/test/support/data_case.ex", __DIR__)

{:ok, _} = Application.ensure_all_started(:amic_store)

Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)

ExUnit.start()
