defmodule Mix.Tasks.Amic.GraphViewFixture do
  @shortdoc "Writes a GraphView JSON fixture for the GUI visual check"

  @moduledoc """
  Writes a deterministic `AmicApi.GraphView` payload to a file.

      mix amic.graph_view_fixture --out /tmp/graph_view.json

  ## Why a Mix task rather than a script

  The GUI visual check in CI needs a real graph view to inject into the page, and
  building one requires the application and the database. A Mix task gets both
  without a bespoke script, and it is the same code path the API uses.

  The fixture is seeded into the database by the CI job, so the task only has to
  read it.

  ## No listener

  The task builds a view; it does not serve one. Starting Bandit would collide
  with a server already running on the same port, which is exactly what happened
  the first time this ran alongside one.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    {opts, _rest, _invalid} = OptionParser.parse(args, strict: [out: :string, actor: :string])

    out = Keyword.get(opts, :out, "graph_view.json")
    actor = Keyword.get(opts, :actor, "https://a.example/alice")

    # Only the store is needed; the HTTP listener is not.
    Application.put_env(:amic_api, :start_server, false)

    Mix.Task.run("app.start")

    case AmicApi.GraphView.build(actor, langs: []) do
      {:ok, view} ->
        File.write!(out, Jason.encode!(view))
        Mix.shell().info("Wrote a graph view for #{actor} to #{out}")

      {:error, :not_found} ->
        Mix.raise("actor #{actor} is not in the store — seed it first")
    end
  end
end
