defmodule Mix.Tasks.Amic.Bench do
  @shortdoc "Runs the ranking benchmarks and enforces their budgets"

  @moduledoc """
  Runs the ranking benchmarks.

      mix amic.bench

  Exits non-zero when any scenario exceeds its budget, so this can gate CI.

  ## Why benchmarks rather than only tests

  Tests assert correctness, and correctness does not degrade when the walk
  becomes quadratic — the results are still right, just slow. Profiling in
  Phase 7 found three such problems that every test passed through.

  The budgets are deliberately loose: they catch order-of-magnitude regressions,
  not noise. A machine half the speed of the reference will still pass.

  ## Options

    * `--scenario NAME` — run one scenario only
    * `--json` — emit machine-readable output for CI
  """

  use Mix.Task

  alias AmicCore.Bench.Ranking

  @impl Mix.Task
  def run(args) do
    {opts, _rest, _invalid} =
      OptionParser.parse(args, strict: [scenario: :string, json: :boolean])

    Mix.Task.run("app.start")

    results = Enum.map(select(opts), &Ranking.run/1)
    failed = Enum.reject(results, & &1.ok)

    if Keyword.get(opts, :json) do
      IO.puts(Jason.encode!(%{results: results, ok: failed == []}, pretty: true))
    else
      IO.puts(Ranking.format(results))
    end

    if failed == [] do
      :ok
    else
      Mix.raise("#{length(failed)} scenario(s) exceeded budget")
    end
  end

  defp select(opts) do
    case Keyword.get(opts, :scenario) do
      nil ->
        Ranking.scenarios()

      name ->
        case Enum.filter(Ranking.scenarios(), &(&1.name == name)) do
          [] -> Mix.raise("unknown scenario #{inspect(name)}")
          found -> found
        end
    end
  end
end
