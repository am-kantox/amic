defmodule AmicCore.Bench.Ranking do
  @moduledoc """
  Ranking benchmarks.

  Run with:

      mix amic.bench

  ## Why this exists

  Profiling in Phase 7 found three real performance problems that no test
  caught, because tests assert correctness and correctness does not degrade when
  the walk becomes quadratic. These benchmarks are the regression guard.

  ## Budgets

  Each scenario has a budget in milliseconds. Exceeding it fails the run, so a
  change that makes the walk ten times slower is caught in CI rather than in
  production. The budgets are deliberately loose — they catch order-of-magnitude
  regressions, not noise.

  ## Determinism

  Graphs are built from a fixed seed and the walk is deterministic, so the
  numbers are comparable across runs and machines of similar speed.
  """

  alias AmicCore.{Graph, Score}
  alias AmicCore.Rank.Walk

  @type scenario :: %{
          name: String.t(),
          actors: pos_integer(),
          degree: pos_integer(),
          budget_ms: number()
        }

  @scenarios [
    %{name: "small", actors: 100, degree: 3, budget_ms: 50},
    %{name: "medium", actors: 1_000, degree: 3, budget_ms: 100},
    %{name: "large", actors: 5_000, degree: 3, budget_ms: 300},
    %{name: "xlarge", actors: 20_000, degree: 3, budget_ms: 1_500}
  ]

  @doc """
  All benchmark scenarios.
  """
  @spec scenarios() :: [scenario()]
  def scenarios, do: @scenarios

  @doc """
  Build a deterministic graph with `actors` nodes and roughly `degree` out-edges
  each.

  Uses a fixed arithmetic pattern rather than `:rand` so the graph is identical
  on every run and every machine.
  """
  @spec build_graph(pos_integer(), pos_integer()) :: Graph.t()
  def build_graph(actors, degree) do
    graph =
      Enum.reduce(1..actors, Graph.new(), fn i, acc ->
        Graph.put_actor(acc, id: "a#{i}", langs: [lang_for(i)], topics: topics_for(i))
      end)

    Enum.reduce(1..actors, graph, fn i, acc ->
      Enum.reduce(1..degree, acc, fn k, inner ->
        j = rem(i * 7 + k * 13, actors) + 1

        if i == j do
          inner
        else
          Graph.add_edge(inner, "a#{i}", "a#{j}", :social)
        end
      end)
    end)
  end

  defp lang_for(i), do: Enum.at(["ca", "en", "es"], rem(i, 3))
  defp topics_for(i), do: %{Enum.at(["rust", "music", "cooking"], rem(i, 3)) => 1.0}

  @doc """
  Run one scenario and return its timing.

  Returns `%{name, actors, edges, walk_ms, rerank_ms, total_ms, budget_ms, ok}`.
  """
  @spec run(scenario()) :: map()
  def run(%{name: name, actors: actors, degree: degree, budget_ms: budget}) do
    graph = build_graph(actors, degree)

    # Warm up so the first measurement is not dominated by module loading.
    _ = Walk.rank(graph, "a1", limit: 200)

    {walk_us, {:ok, candidates}} = :timer.tc(fn -> Walk.rank(graph, "a1", limit: 200) end)

    {rerank_us, _} =
      :timer.tc(fn -> Score.rerank(graph, "a1", candidates, limit: 20) end)

    total_ms = (walk_us + rerank_us) / 1000

    %{
      name: name,
      actors: Graph.size(graph),
      edges: Graph.edge_count(graph),
      walk_ms: walk_us / 1000,
      rerank_ms: rerank_us / 1000,
      total_ms: total_ms,
      budget_ms: budget,
      ok: total_ms <= budget
    }
  end

  @doc """
  Run every scenario.

  Returns `{:ok, results}` when all are within budget, or `{:error, results}`
  when any exceeded it.
  """
  @spec run_all() :: {:ok, [map()]} | {:error, [map()]}
  def run_all do
    results = Enum.map(@scenarios, &run/1)

    if Enum.all?(results, & &1.ok) do
      {:ok, results}
    else
      {:error, results}
    end
  end

  @doc """
  Render results as a table.
  """
  @spec format([map()]) :: String.t()
  def format(results) do
    header =
      pad("scenario", 12) <>
        pad("actors", 9) <>
        pad("edges", 9) <>
        pad("walk ms", 10) <> pad("rerank ms", 12) <> pad("total ms", 10) <> "budget"

    rows =
      Enum.map(results, fn r ->
        pad(r.name, 12) <>
          pad(to_string(r.actors), 9) <>
          pad(to_string(r.edges), 9) <>
          pad(fmt(r.walk_ms), 10) <>
          pad(fmt(r.rerank_ms), 12) <>
          pad(fmt(r.total_ms), 10) <>
          if(r.ok, do: "#{r.budget_ms} ok", else: "#{r.budget_ms} OVER")
      end)

    Enum.join([header | rows], "\n")
  end

  defp pad(value, width), do: String.pad_trailing(value, width)
  defp fmt(value), do: :erlang.float_to_binary(value / 1, decimals: 1)
end
