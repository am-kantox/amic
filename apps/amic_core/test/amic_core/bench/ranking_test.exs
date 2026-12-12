defmodule AmicCore.Bench.RankingTest do
  @moduledoc """
  Budget enforcement for the ranking benchmarks.

  These run as ordinary tests so `mix test` catches performance regressions, not
  only the dedicated `mix amic.bench` task. Tests assert correctness; correctness
  does not degrade when the walk becomes quadratic, which is exactly how the
  Phase 7 problems slipped through.
  """
  use ExUnit.Case, async: false

  alias AmicCore.Bench.Ranking

  @moduletag timeout: 120_000

  describe "build_graph/2" do
    test "produces the requested actor count" do
      assert AmicCore.Graph.size(Ranking.build_graph(50, 3)) == 50
    end

    test "produces roughly the requested degree" do
      graph = Ranking.build_graph(50, 3)
      # Some edges are skipped when the arithmetic lands on a self-loop.
      assert AmicCore.Graph.edge_count(graph) >= 50 * 2
    end

    test "is deterministic" do
      a = Ranking.build_graph(30, 3)
      b = Ranking.build_graph(30, 3)

      assert a.edges == b.edges
      assert a.actors == b.actors
    end

    test "assigns languages and topics" do
      graph = Ranking.build_graph(10, 2)
      actor = graph.actors["a1"]

      assert actor.langs != []
      assert map_size(actor.topics) == 1
    end
  end

  describe "scenarios/0" do
    test "every scenario has a name, size and budget" do
      Enum.each(Ranking.scenarios(), fn s ->
        assert is_binary(s.name)
        assert s.actors > 0
        assert s.degree > 0
        assert s.budget_ms > 0
      end)
    end

    test "scenario names are unique" do
      names = Enum.map(Ranking.scenarios(), & &1.name)
      assert names == Enum.uniq(names)
    end
  end

  describe "budget enforcement" do
    # Only the small and medium scenarios run under `mix test`: the large ones
    # would make the suite slow, and `mix amic.bench` covers them.
    @tag timeout: 60_000
    test "small scenario is within budget" do
      result = Ranking.run(%{name: "small", actors: 100, degree: 3, budget_ms: 50})

      assert result.ok,
             "#{result.name} took #{result.total_ms}ms, budget #{result.budget_ms}ms"
    end

    @tag timeout: 60_000
    test "medium scenario is within budget" do
      result = Ranking.run(%{name: "medium", actors: 1_000, degree: 3, budget_ms: 100})

      assert result.ok,
             "#{result.name} took #{result.total_ms}ms, budget #{result.budget_ms}ms"
    end
  end

  describe "format/1" do
    test "renders a header and one row per result" do
      results = [
        %{
          name: "small",
          actors: 100,
          edges: 290,
          walk_ms: 1.0,
          rerank_ms: 0.5,
          total_ms: 1.5,
          budget_ms: 50,
          ok: true
        }
      ]

      output = Ranking.format(results)
      assert output =~ "scenario"
      assert output =~ "small"
      assert output =~ "ok"
    end

    test "marks an over-budget scenario" do
      results = [
        %{
          name: "slow",
          actors: 10,
          edges: 20,
          walk_ms: 999.0,
          rerank_ms: 0.0,
          total_ms: 999.0,
          budget_ms: 1,
          ok: false
        }
      ]

      assert Ranking.format(results) =~ "OVER"
    end
  end
end
