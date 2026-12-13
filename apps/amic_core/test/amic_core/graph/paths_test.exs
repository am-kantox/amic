defmodule AmicCore.Graph.PathsTest do
  use ExUnit.Case, async: true

  alias AmicCore.Graph
  alias AmicCore.Graph.Paths

  defp chain do
    Graph.new()
    |> then(fn g -> Enum.reduce(~w(a b c d), g, &Graph.put_actor(&2, id: &1)) end)
    |> Graph.add_edge("a", "b", :social, 1.0)
    |> Graph.add_edge("b", "c", :social, 1.0)
    |> Graph.add_edge("c", "d", :social, 1.0)
  end

  # A strong 3-hop route and a weak 2-hop shortcut.
  defp strong_vs_short do
    Graph.new()
    |> then(fn g -> Enum.reduce(~w(a b c d e), g, &Graph.put_actor(&2, id: &1)) end)
    |> Graph.add_edge("a", "b", :social, 1.0)
    |> Graph.add_edge("b", "c", :social, 1.0)
    |> Graph.add_edge("c", "d", :social, 1.0)
    |> Graph.add_edge("a", "e", :social, 0.1)
    |> Graph.add_edge("e", "d", :social, 0.1)
  end

  describe "find/4" do
    test "finds a direct neighbour" do
      assert {:ok, path} = Paths.find(chain(), "a", "b")
      assert path.length == 1
      assert Paths.format(path) == "a -> b"
    end

    test "finds a multi-hop path" do
      assert {:ok, path} = Paths.find(chain(), "a", "d")
      assert path.length == 3
      assert Paths.format(path) == "a -> b -> c -> d"
    end

    test "prefers a strong path over a shorter weak one" do
      {:ok, path} = Paths.find(strong_vs_short(), "a", "d")

      # The 3-hop route through strong edges beats the 2-hop weak shortcut.
      assert path.length == 3
      assert Paths.format(path) == "a -> b -> c -> d"
    end

    test "reports the edge weight on each hop" do
      {:ok, path} = Paths.find(chain(), "a", "c")

      assert Enum.all?(path.hops, fn hop -> hop.weight == 1.0 end)
    end

    test "reports the layers on each hop" do
      {:ok, path} = Paths.find(chain(), "a", "b")
      assert [%{layers: %{social: 1.0}}] = path.hops
    end

    test "returns an empty path for the same actor" do
      assert {:ok, %{hops: [], length: 0}} = Paths.find(chain(), "a", "a")
      assert Paths.format(%{hops: []}) == "(same actor)"
    end

    test "returns :no_path when disconnected" do
      g =
        Graph.new()
        |> Graph.put_actor(id: "a")
        |> Graph.put_actor(id: "b")

      assert {:error, :no_path} = Paths.find(g, "a", "b")
    end

    test "returns :unknown_actor for an unknown source" do
      assert {:error, :unknown_actor} = Paths.find(chain(), "zzz", "a")
    end

    test "returns :unknown_actor for an unknown target" do
      assert {:error, :unknown_actor} = Paths.find(chain(), "a", "zzz")
    end

    test "respects max_depth" do
      assert {:error, :no_path} = Paths.find(chain(), "a", "d", max_depth: 2)
      assert {:ok, _} = Paths.find(chain(), "a", "d", max_depth: 3)
    end

    test "is deterministic" do
      assert Paths.find(chain(), "a", "d") == Paths.find(chain(), "a", "d")
    end
  end

  describe "direction" do
    test "by default traverses edges undirected" do
      # b -> a only; from a we can still reach b.
      g =
        Graph.new()
        |> Graph.put_actor(id: "a")
        |> Graph.put_actor(id: "b")
        |> Graph.add_edge("b", "a", :social)

      assert {:ok, path} = Paths.find(g, "a", "b")
      assert path.length == 1
    end

    test "directed: true respects the arrows" do
      g =
        Graph.new()
        |> Graph.put_actor(id: "a")
        |> Graph.put_actor(id: "b")
        |> Graph.add_edge("b", "a", :social)

      assert {:error, :no_path} = Paths.find(g, "a", "b", directed: true)
      assert {:ok, _} = Paths.find(g, "b", "a", directed: true)
    end
  end

  describe "format/1" do
    test "renders a path as a chain" do
      {:ok, path} = Paths.find(chain(), "a", "d")
      assert Paths.format(path) == "a -> b -> c -> d"
    end
  end
end
