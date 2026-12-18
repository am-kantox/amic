defmodule AmicCore.Rank.StoreTest do
  @moduledoc """
  Tests for the Rust-owned graph store.

  The store is the shape where Rust actually wins: build once, query many times,
  no per-call conversion. It must agree with the pure-Elixir engine, because it
  is an accelerator rather than a different ranking.

  ## Skipping when the NIF is absent

  The store is **optional by design**, and the main CI job does not build the
  shared library. A missing library is a normal state, so these tests are tagged
  `:nif` and excluded by `test_helper.exs` when it is not there. The dedicated
  NIF job builds it and runs them with `--include nif`.
  """
  use ExUnit.Case, async: false

  alias AmicCore.{Graph, Synthetic}
  alias AmicCore.Rank.{Nif, Store, Walk}

  @moduletag :nif

  defp chain do
    Graph.new()
    |> then(fn g -> Enum.reduce(~W(a b c d), g, &Graph.put_actor(&2, id: &1)) end)
    |> Graph.add_edge("a", "b", :social)
    |> Graph.add_edge("b", "c", :social)
    |> Graph.add_edge("c", "d", :social)
  end

  describe "available?/0" do
    test "reports a boolean" do
      assert is_boolean(Store.available?())
    end
  end

  describe "from_graph/1" do
    test "builds a store with the right shape" do
      {:ok, store} = Store.from_graph(chain())

      assert Store.size(store) == 4
      assert Store.edge_count(store) == 3
    end

    test "handles an empty graph" do
      {:ok, store} = Store.from_graph(Graph.new())
      assert Store.size(store) == 0
    end
  end

  describe "rank/3" do
    test "returns the same ranking as the Elixir engine" do
      graph = chain()

      {:ok, store} = Store.from_graph(graph)
      {:ok, from_store} = Store.rank(store, "a", limit: 10)
      {:ok, from_elixir} = Walk.rank(graph, "a", limit: 10)

      assert Enum.map(from_store, fn {a, _} -> a end) ==
               Enum.map(from_elixir, fn {a, _} -> a end)
    end

    test "scores agree to floating-point precision" do
      graph = chain()

      {:ok, store} = Store.from_graph(graph)
      {:ok, from_store} = Store.rank(store, "a", limit: 10)
      {:ok, from_elixir} = Walk.rank(graph, "a", limit: 10)

      Enum.each(Enum.zip(from_store, from_elixir), fn {{_a, s1}, {_b, s2}} ->
        assert_in_delta s1, s2, 1.0e-9
      end)
    end

    test "agrees on a larger community graph" do
      graph = Synthetic.Communities.build(per_community: 10)

      {:ok, store} = Store.from_graph(graph)
      {:ok, from_store} = Store.rank(store, "a1", limit: 20)
      {:ok, from_elixir} = Walk.rank(graph, "a1", limit: 20)

      assert Enum.map(from_store, fn {a, _} -> a end) ==
               Enum.map(from_elixir, fn {a, _} -> a end)
    end

    test "never returns the seed" do
      {:ok, store} = Store.from_graph(chain())
      {:ok, results} = Store.rank(store, "a")

      refute Enum.any?(results, fn {actor, _} -> actor == "a" end)
    end

    test "rejects an unknown seed" do
      {:ok, store} = Store.from_graph(chain())
      assert {:error, {:unknown_seed, "zzz"}} = Store.rank(store, "zzz")
    end

    test "respects the limit" do
      {:ok, store} = Store.from_graph(chain())
      {:ok, results} = Store.rank(store, "a", limit: 1)
      assert length(results) == 1
    end

    test "respects the exclude option" do
      {:ok, store} = Store.from_graph(chain())
      {:ok, results} = Store.rank(store, "a", exclude: ["b"])

      refute Enum.any?(results, fn {actor, _} -> actor == "b" end)
    end

    test "is deterministic" do
      {:ok, store} = Store.from_graph(chain())
      assert Store.rank(store, "a") == Store.rank(store, "a")
    end

    test "can be queried repeatedly without rebuilding" do
      {:ok, store} = Store.from_graph(chain())

      first = Store.rank(store, "a")
      second = Store.rank(store, "a")
      third = Store.rank(store, "a")

      assert first == second
      assert second == third
    end

    test "different seeds give different results" do
      {:ok, store} = Store.from_graph(chain())

      {:ok, from_a} = Store.rank(store, "a")
      {:ok, from_d} = Store.rank(store, "d")

      refute from_a == from_d
    end
  end

  describe "resource lifetime" do
    test "a store survives garbage collection" do
      {:ok, store} = Store.from_graph(chain())

      # Force a GC cycle; the resource must still be valid.
      :erlang.garbage_collect()
      Process.sleep(10)

      assert {:ok, results} = Store.rank(store, "a")
      assert results != []
    end

    test "many stores can coexist" do
      stores =
        for _ <- 1..10 do
          {:ok, store} = Store.from_graph(chain())
          store
        end

      Enum.each(stores, fn store ->
        assert {:ok, _} = Store.rank(store, "a")
      end)
    end
  end

  describe "Nif store primitives" do
    test "store_index_of resolves ids" do
      {:ok, store} = Store.from_graph(chain())

      assert Nif.store_index_of(store, "a") == 0
      assert Nif.store_index_of(store, "nope") == nil
    end

    test "store_id_at resolves indices" do
      {:ok, store} = Store.from_graph(chain())

      assert Nif.store_id_at(store, 0) == "a"
      assert Nif.store_id_at(store, 99) == nil
    end

    test "store_rank rejects an out-of-range seed index" do
      {:ok, store} = Store.from_graph(chain())

      assert {:error, {:unknown_seed, _}} =
               Nif.store_rank(store, 99, %Nif.Opts{limit: 1})
    end

    test "store_rank rejects an invalid restart" do
      {:ok, store} = Store.from_graph(chain())

      assert {:error, {:invalid_restart, _}} =
               Nif.store_rank(store, 0, %Nif.Opts{limit: 1, restart: 1.5})
    end
  end
end
