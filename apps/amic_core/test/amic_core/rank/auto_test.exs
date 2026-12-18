defmodule AmicCore.Rank.AutoTest do
  @moduledoc """
  Tests that the Rust NIF and the pure-Elixir walk agree.

  The NIF is an accelerator, not a different ranking. If these tests fail, the
  accelerator has changed behaviour and should not be enabled.

  ## Skipping when the NIF is absent

  The NIF is **optional by design**: Amic runs on the pure-Elixir engine without
  it, and most deployments will not build it. A missing shared library is
  therefore a normal state, not a failure, so the NIF-dependent tests are
  excluded rather than flunked.

  `@moduletag :nif` marks them; the suite excludes that tag unless the NIF is
  available, which is decided in `test_helper.exs`. To run them explicitly:

      mix amic.build_nif
      mix test --include nif
  """
  use ExUnit.Case, async: false

  alias AmicCore.Graph
  alias AmicCore.Rank.{Auto, Nif, Walk}

  setup do
    previous = Application.get_env(:amic_core, :engine)
    on_exit(fn -> restore(previous) end)
    :ok
  end

  defp restore(nil), do: Application.delete_env(:amic_core, :engine)
  defp restore(value), do: Application.put_env(:amic_core, :engine, value)

  defp chain do
    Graph.new()
    |> Graph.put_actor(id: "a")
    |> Graph.put_actor(id: "b")
    |> Graph.put_actor(id: "c")
    |> Graph.put_actor(id: "d")
    |> Graph.add_edge("a", "b", :social)
    |> Graph.add_edge("b", "c", :social)
    |> Graph.add_edge("c", "d", :social)
  end

  defp mesh(n, degree) do
    g = Enum.reduce(1..n, Graph.new(), fn i, acc -> Graph.put_actor(acc, id: "a#{i}") end)

    Enum.reduce(1..n, g, fn i, acc ->
      Enum.reduce(1..degree, acc, fn k, inner ->
        j = rem(i * 7 + k * 13, n) + 1
        if i == j, do: inner, else: Graph.add_edge(inner, "a#{i}", "a#{j}", :social)
      end)
    end)
  end

  describe "engine/0 selection" do
    test "auto stays on Elixir, because measurement showed the NIF loses" do
      Application.put_env(:amic_core, :engine, :auto)

      # The NIF is correct but slower end-to-end above ~2000 actors, because the
      # graph must cross the boundary on every call. See the moduledoc.
      assert Auto.engine() == :elixir
    end

    test "explicit :elixir is honoured" do
      Application.put_env(:amic_core, :engine, :elixir)
      assert Auto.engine() == :elixir
    end

    test "explicit :nif is honoured" do
      Application.put_env(:amic_core, :engine, :nif)
      assert Auto.engine() == :nif
    end
  end

  describe "NIF availability" do
    test "available?/0 reports a boolean" do
      assert is_boolean(Nif.available?())
    end
  end

  describe "equivalence with the Elixir walk" do
    @describetag :nif

    test "both engines agree on a chain" do
      Application.put_env(:amic_core, :engine, :elixir)
      elixir = Walk.rank(chain(), "a", limit: 10)

      Application.put_env(:amic_core, :engine, :nif)
      nif = Auto.rank(chain(), "a", limit: 10)

      assert {:ok, elixir_results} = elixir
      assert {:ok, nif_results} = nif

      assert Enum.map(elixir_results, fn {a, _} -> a end) ==
               Enum.map(nif_results, fn {a, _} -> a end)

      Enum.each(Enum.zip(elixir_results, nif_results), fn {{_a, s1}, {_b, s2}} ->
        assert_in_delta s1, s2, 1.0e-9
      end)
    end

    test "both engines agree on a mesh" do
      graph = mesh(60, 3)

      Application.put_env(:amic_core, :engine, :elixir)
      {:ok, elixir} = Walk.rank(graph, "a1", limit: 20)

      Application.put_env(:amic_core, :engine, :nif)
      {:ok, nif} = Auto.rank(graph, "a1", limit: 20)

      assert Enum.map(elixir, fn {a, _} -> a end) == Enum.map(nif, fn {a, _} -> a end)
    end

    test "both engines exclude the seed" do
      Application.put_env(:amic_core, :engine, :nif)
      {:ok, results} = Auto.rank(chain(), "a", limit: 10)

      refute Enum.any?(results, fn {actor, _} -> actor == "a" end)
    end

    test "both engines reject an unknown seed" do
      Application.put_env(:amic_core, :engine, :nif)
      assert {:error, {:unknown_seed, "zzz"}} = Auto.rank(chain(), "zzz")
    end

    test "both engines reject an invalid restart" do
      Application.put_env(:amic_core, :engine, :nif)
      assert {:error, {:invalid_restart, _}} = Auto.rank(chain(), "a", restart: 1.5)
    end

    test "the NIF is deterministic" do
      Application.put_env(:amic_core, :engine, :nif)
      graph = mesh(40, 3)

      assert Auto.rank(graph, "a1", limit: 20) == Auto.rank(graph, "a1", limit: 20)
    end
  end

  describe "domain filtering applies to the NIF path" do
    @describetag :nif

    test "excludes opted-out actors" do
      Application.put_env(:amic_core, :engine, :nif)

      graph = Graph.put_actor(chain(), id: "b", opted_out: true)

      {:ok, results} = Auto.rank(graph, "a")
      refute Enum.any?(results, fn {actor, _} -> actor == "b" end)
    end

    test "excludes non-discoverable actors" do
      Application.put_env(:amic_core, :engine, :nif)

      graph = Graph.put_actor(chain(), id: "b", discoverable: false)

      {:ok, results} = Auto.rank(graph, "a")
      refute Enum.any?(results, fn {actor, _} -> actor == "b" end)
    end

    test "applies the language filter" do
      Application.put_env(:amic_core, :engine, :nif)

      graph =
        Graph.new()
        |> Graph.put_actor(id: "a", langs: ["ca"])
        |> Graph.put_actor(id: "b", langs: ["ca"])
        |> Graph.put_actor(id: "c", langs: ["en"])
        |> Graph.add_edge("a", "b", :social)
        |> Graph.add_edge("a", "c", :social)

      {:ok, results} = Auto.rank(graph, "a", langs: ["ca"])
      assert Enum.map(results, fn {a, _} -> a end) == ["b"]
    end

    test "applies the subject filter" do
      Application.put_env(:amic_core, :engine, :nif)

      graph =
        Graph.new()
        |> Graph.put_actor(id: "a", topics: %{"rust" => 1.0})
        |> Graph.put_actor(id: "b", topics: %{"rust" => 1.0})
        |> Graph.put_actor(id: "c", topics: %{"music" => 1.0})
        |> Graph.add_edge("a", "b", :social)
        |> Graph.add_edge("a", "c", :social)

      {:ok, results} = Auto.rank(graph, "a", subjects: ["rust"])
      assert Enum.map(results, fn {a, _} -> a end) == ["b"]
    end

    test "respects the exclude option" do
      Application.put_env(:amic_core, :engine, :nif)
      {:ok, results} = Auto.rank(chain(), "a", exclude: ["b"])

      refute Enum.any?(results, fn {actor, _} -> actor == "b" end)
    end

    test "respects the limit" do
      Application.put_env(:amic_core, :engine, :nif)
      {:ok, results} = Auto.rank(chain(), "a", limit: 1)
      assert length(results) == 1
    end
  end

  describe "explicit :nif without the library" do
    test "fails loudly rather than silently substituting" do
      # Only meaningful when the library really is absent.
      unless Nif.available?() do
        Application.put_env(:amic_core, :engine, :nif)
        assert {:error, :nif_not_available} = Auto.rank(chain(), "a")
      end
    end
  end
end
