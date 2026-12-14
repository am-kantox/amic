alias AmicStore.Repo

# Share the store's DataCase so API tests can use the sandbox.
Code.require_file("../../amic_store/test/support/data_case.ex", __DIR__)

{:ok, _} = Application.ensure_all_started(:amic_store)

# The API application must run so its caches and the hourly limiter exist.
# `start_server: false` (config/test.exs) keeps Bandit from binding a port.
{:ok, _} = Application.ensure_all_started(:amic_api)

Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)

ExUnit.start()
