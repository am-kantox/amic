alias AmicStore.Repo

# Load shared test support (DataCase) before any test module compiles.
Code.require_file("support/data_case.ex", __DIR__)

{:ok, _} = Application.ensure_all_started(:amic_store)

Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)

ExUnit.start()
