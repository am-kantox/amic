alias AmicStore.Repo

# Share the store's DataCase so crawl tests can use the sandbox.
Code.require_file("../../amic_store/test/support/data_case.ex", __DIR__)

# The crawl tests that exercise the Ecto store need a live repository. Tests
# that use fake stores do not touch it, but starting it unconditionally keeps
# the sandbox mode consistent across the suite.
{:ok, _} = Application.ensure_all_started(:amic_store)
{:ok, _} = Application.ensure_all_started(:amic_crawl)

Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)

ExUnit.start()
