# The Rust NIF is optional by design: Amic runs on the pure-Elixir engine without
# it, and most deployments (including CI's main test job) do not build it.
#
# Tests tagged `:nif` exercise the accelerator's equivalence with the Elixir
# engine. They are excluded when the shared library is absent, because a missing
# optional dependency is a normal state rather than a failure.
#
# To run them:
#
#     mix amic.build_nif
#     mix test --include nif
#
nif_available? =
  case Code.ensure_loaded(AmicCore.Rank.Nif) do
    {:module, _} -> AmicCore.Rank.Nif.available?()
    _ -> false
  end

exclude =
  if nif_available? do
    []
  else
    [:nif]
  end

ExUnit.start(exclude: exclude)
