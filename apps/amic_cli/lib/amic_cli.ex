defmodule AmicCli do
  @moduledoc """
  Command-line interface for Amic.

  Verbs:

      amic suggest     --graph FILE --user ID [--limit N] [--langs ca,en]
      amic explain     --graph FILE --from ID --to ID
      amic generate    --out FILE [--actors N] [--seed N]
      amic crawl       --seed URL [--depth N] [--max-actors N]
      amic db-suggest  --user AP_ID [--limit N] [--langs ca,en]

  `suggest`, `explain` and `generate` work on a JSON fixture and need no
  database. `crawl` and `db-suggest` require Postgres (see
  `config/config.exs`).
  """

  alias AmicCore.{Graph, Score, Synthetic}
  alias AmicCore.Rank.Walk

  @doc """
  Entry point for the escript.

  Returns a process exit status.
  """
  @spec main([String.t()]) :: :ok
  def main(argv) do
    case run(argv) do
      :ok ->
        :ok

      {:error, message} ->
        IO.puts(:stderr, "amic: #{message}")
        System.halt(1)
    end
  end

  @doc """
  Dispatch a command. Returns `:ok` or `{:error, message}`.

  Kept separate from `main/1` so it is testable without halting the VM.
  """
  @spec run([String.t()]) :: :ok | {:error, String.t()}
  def run(["help" | _]), do: print_help()
  def run(["--help" | _]), do: print_help()
  def run(["-h" | _]), do: print_help()
  def run(["suggest" | rest]), do: suggest(rest)
  def run(["explain" | rest]), do: explain(rest)
  def run(["generate" | rest]), do: generate(rest)
  def run(["crawl" | rest]), do: with_db(fn -> crawl(rest) end)
  def run(["db-suggest" | rest]), do: with_db(fn -> db_suggest(rest) end)
  def run(["budget" | rest]), do: with_db(fn -> budget(rest) end)
  def run(["bridges" | rest]), do: bridges(rest)
  def run(["db-bridges" | rest]), do: with_db(fn -> db_bridges(rest) end)
  def run(["reciprocal" | rest]), do: reciprocal(rest)
  def run(["db-reciprocal" | rest]), do: with_db(fn -> db_reciprocal(rest) end)
  def run(["why-not" | rest]), do: why_not(rest)
  def run(["db-why-not" | rest]), do: with_db(fn -> db_why_not(rest) end)
  def run(["health" | rest]), do: with_db(fn -> health(rest) end)
  def run([]), do: {:error, usage()}
  def run([other | _]), do: {:error, "unknown command #{inspect(other)}\n\n" <> usage()}

  defp print_help do
    IO.puts(usage())
    :ok
  end

  defp with_db(fun) do
    with {:ok, _} <- Application.ensure_all_started(:amic_store),
         {:ok, _} <- Application.ensure_all_started(:amic_crawl) do
      fun.()
    else
      {:error, reason} -> {:error, "could not start Amic applications: #{inspect(reason)}"}
    end
  end

  defp usage do
    """
    Usage:
      amic suggest        --graph FILE --user ID [--limit N] [--langs ca,en]
      amic explain        --graph FILE --from ID --to ID
      amic generate       --out FILE [--actors N] [--seed N] [--communities]
      amic bridges        --graph FILE --user ID [--limit N] [--langs ca,en]
      amic reciprocal     --graph FILE --user ID [--limit N] [--langs ca,en]
      amic why-not        --graph FILE --user ID --actor ID [--langs ca,en]
      amic crawl          --seed URL [--depth N] [--max-actors N]
      amic db-suggest     --user AP_ID [--limit N] [--langs ca,en]
      amic db-bridges     --user AP_ID [--limit N] [--langs ca,en]
      amic db-reciprocal  --user AP_ID [--limit N] [--langs ca,en]
      amic db-why-not     --user AP_ID --actor ID [--langs ca,en]
      amic health         [--limit N]
      amic budget         [--host HOST] [--reset HOST]

    `crawl`, `db-*`, `health` and `budget` require Postgres.
    """
  end

  # --- verbs ----------------------------------------------------------------

  defp suggest(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, path} <- fetch(opts, "graph"),
         {:ok, user} <- fetch(opts, "user"),
         {:ok, graph} <- load_graph(path) do
      limit = opts |> Map.get("limit", "20") |> String.to_integer()
      langs = opts |> Map.get("langs", "") |> split_langs()

      case Walk.rank(graph, user, limit: 200, langs: langs) do
        {:error, reason} ->
          {:error, inspect(reason)}

        {:ok, candidates} ->
          results = Score.rerank(graph, user, candidates, limit: limit)
          print_suggestions(user, results)
          :ok
      end
    end
  end

  defp explain(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, path} <- fetch(opts, "graph"),
         {:ok, from} <- fetch(opts, "from"),
         {:ok, to} <- fetch(opts, "to"),
         {:ok, graph} <- load_graph(path) do
      print_direct_edge(graph, from, to)
      print_path(graph, from, to)
      :ok
    end
  end

  defp print_direct_edge(graph, from, to) do
    case Map.get(graph.edges, {from, to}) do
      nil ->
        IO.puts("No direct edge #{from} -> #{to}.")

      edge ->
        IO.puts("#{from} -> #{to}")
        IO.puts("  weight: #{Float.round(edge.weight, 4)}")

        edge.layers
        |> Enum.sort_by(fn {layer, _} -> to_string(layer) end)
        |> Enum.each(fn {layer, w} ->
          IO.puts("  #{layer}: #{Float.round(w, 4)}")
        end)
    end
  end

  # "How are these two connected?" — the weighted shortest path, which is often
  # more informative than the direct edge (there may not be one).
  defp print_path(graph, from, to) do
    case AmicCore.Graph.Paths.find(graph, from, to) do
      {:ok, %{hops: []}} ->
        IO.puts("\n#{from} and #{to} are the same actor.")

      {:ok, path} ->
        IO.puts("\nShortest weighted path (#{path.length} hop(s)):")
        IO.puts("  #{AmicCore.Graph.Paths.format(path)}")

        Enum.each(path.hops, fn hop ->
          layers =
            hop.layers
            |> Enum.sort_by(fn {layer, _} -> to_string(layer) end)
            |> Enum.map_join(", ", fn {layer, w} -> "#{layer} #{Float.round(w, 2)}" end)

          suffix = if layers == "", do: "", else: " [#{layers}]"
          IO.puts("    #{hop.from} -> #{hop.to}  (#{Float.round(hop.weight, 3)})#{suffix}")
        end)

      {:error, :no_path} ->
        IO.puts("\nNo path between them in this graph.")

      {:error, :unknown_actor} ->
        IO.puts("\nOne of them is not in the graph.")
    end
  end

  defp generate(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, out} <- fetch(opts, "out") do
      actors = opts |> Map.get("actors", "50") |> String.to_integer()
      seed = opts |> Map.get("seed", "42") |> String.to_integer()

      # `--communities` produces the shape bridges exist for: two clusters with
      # one connector. The default generator is densely interconnected, which is
      # fine for ranking mechanics but has no communities to bridge.
      graph =
        case Map.get(opts, "communities") do
          "true" ->
            AmicCore.Synthetic.Communities.build(per_community: max(div(actors, 2), 2))

          _ ->
            Synthetic.build(actors: actors, seed: seed)
        end

      graph
      |> Synthetic.to_map()
      |> Jason.encode!(pretty: true)
      |> then(&File.write!(out, &1))

      IO.puts("Wrote #{Graph.size(graph)} actors to #{out}")
      :ok
    end
  end

  defp db_suggest(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, user} <- fetch(opts, "user") do
      limit = opts |> Map.get("limit", "20") |> String.to_integer()
      langs = opts |> Map.get("langs", "") |> split_langs()

      case AmicStore.GraphLoader.load_neighbourhood(user, 2) do
        {:error, :not_found} ->
          {:error, "no actor #{user} in the store - run `amic crawl` first"}

        {:ok, graph} ->
          case Walk.rank(graph, user, limit: 200, langs: langs) do
            {:error, reason} ->
              {:error, inspect(reason)}

            {:ok, candidates} ->
              results =
                Score.rerank(graph, user, candidates,
                  limit: limit,
                  instance_health: AmicStore.InstanceHealth.scores()
                )

              print_suggestions(user, results)
              :ok
          end
      end
    end
  end

  defp crawl(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, seed} <- fetch(opts, "seed") do
      max_depth = opts |> Map.get("depth", "2") |> String.to_integer()
      max_actors = opts |> Map.get("max-actors", "500") |> String.to_integer()

      if Map.get(opts, "enqueue") == "true" do
        enqueue_crawl(seed, max_depth: max_depth, max_actors: max_actors)
      else
        run_crawl(seed, max_depth: max_depth, max_actors: max_actors)
      end
    end
  end

  # Synchronous crawl: useful for a one-off, but not durable.
  defp run_crawl(seed, opts) do
    IO.puts("Crawling from #{seed} (depth #{opts[:max_depth]}, max #{opts[:max_actors]})...")

    case AmicCrawl.Crawler.crawl(seed, opts) do
      {:ok, result} ->
        IO.puts("\nCrawl #{result.stopped}.")
        IO.puts("  actors persisted:  #{result.actors}")
        IO.puts("  follows persisted: #{result.follows}")

        if result.deferred != [] do
          IO.puts("  deferred (rate limited): #{length(result.deferred)}")
        end

        :ok

      {:error, reason} ->
        {:error, "crawl failed: #{inspect(reason)}"}
    end
  end

  # Durable crawl: hands the work to Oban, which retries and resumes.
  defp enqueue_crawl(seed, opts) do
    case seed |> AmicCrawl.Worker.CrawlActor.new_job(opts) |> Oban.insert() do
      {:ok, job} ->
        IO.puts("Enqueued #{job.worker} for #{seed} on queue #{job.queue}.")
        :ok

      {:error, reason} ->
        {:error, "could not enqueue crawl: #{inspect(reason)}"}
    end
  end

  # --- output ---------------------------------------------------------------

  # Bridges from a JSON fixture.
  defp bridges(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, path} <- fetch(opts, "graph"),
         {:ok, user} <- fetch(opts, "user"),
         {:ok, graph} <- load_graph(path) do
      limit = opts |> Map.get("limit", "10") |> String.to_integer()
      langs = opts |> Map.get("langs", "") |> split_langs()

      print_bridges(user, AmicCore.Bridge.suggest(graph, user, limit: limit, langs: langs))
      :ok
    end
  end

  # Bridges from the persisted store.
  defp db_bridges(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, user} <- fetch(opts, "user") do
      limit = opts |> Map.get("limit", "10") |> String.to_integer()
      langs = opts |> Map.get("langs", "") |> split_langs()

      case AmicStore.GraphLoader.load_neighbourhood(user, 2) do
        {:error, :not_found} ->
          {:error, "no actor #{user} in the store - run `amic crawl` first"}

        {:ok, graph} ->
          print_bridges(user, AmicCore.Bridge.suggest(graph, user, limit: limit, langs: langs))
          :ok
      end
    end
  end

  defp print_bridges(user, results) do
    if results == [] do
      IO.puts("No bridge suggestions for #{user}.")
    else
      IO.puts("Bridges for #{user} (accounts spanning communities you are not in):\n")

      results
      |> Enum.with_index(1)
      |> Enum.each(fn {{actor, score, reasons}, i} ->
        IO.puts("  #{i}. #{actor}  (score #{Float.round(score, 4)})")
        Enum.each(reasons, fn r -> IO.puts("       - #{r}") end)
      end)
    end
  end

  # Reciprocity: accounts that already follow you, which you do not follow back.
  # The cheapest and highest-conversion suggestion type — the interest is
  # already expressed.
  defp reciprocal(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, path} <- fetch(opts, "graph"),
         {:ok, user} <- fetch(opts, "user"),
         {:ok, graph} <- load_graph(path) do
      limit = opts |> Map.get("limit", "20") |> String.to_integer()
      langs = opts |> Map.get("langs", "") |> split_langs()

      print_reciprocal(
        user,
        AmicCore.Reciprocity.suggest(graph, user, limit: limit, langs: langs)
      )

      :ok
    end
  end

  defp db_reciprocal(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, user} <- fetch(opts, "user") do
      limit = opts |> Map.get("limit", "20") |> String.to_integer()
      langs = opts |> Map.get("langs", "") |> split_langs()

      case AmicStore.GraphLoader.load_neighbourhood(user, 2) do
        {:error, :not_found} ->
          {:error, "no actor #{user} in the store - run `amic crawl` first"}

        {:ok, graph} ->
          print_reciprocal(
            user,
            AmicCore.Reciprocity.suggest(graph, user, limit: limit, langs: langs)
          )

          :ok
      end
    end
  end

  # "Why isn't Bob in my suggestions?" — the question every user asks when a
  # suggestion is missing. The ranking code already knows the answer and
  # currently discards it.
  defp why_not(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, path} <- fetch(opts, "graph"),
         {:ok, user} <- fetch(opts, "user"),
         {:ok, actor} <- fetch(opts, "actor"),
         {:ok, graph} <- load_graph(path) do
      langs = opts |> Map.get("langs", "") |> split_langs()
      limit = opts |> Map.get("limit", "200") |> String.to_integer()

      candidates =
        case AmicCore.Rank.Walk.rank(graph, user, limit: limit, langs: langs) do
          {:ok, c} -> c
          _ -> []
        end

      explanation =
        AmicCore.Explain.why_not(graph, user, actor,
          langs: langs,
          candidates: candidates,
          limit: limit
        )

      print_why_not(user, explanation)
      :ok
    end
  end

  defp db_why_not(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, user} <- fetch(opts, "user"),
         {:ok, actor} <- fetch(opts, "actor") do
      langs = opts |> Map.get("langs", "") |> split_langs()
      limit = opts |> Map.get("limit", "200") |> String.to_integer()

      case AmicStore.GraphLoader.load_neighbourhood(user, 2) do
        {:error, :not_found} ->
          {:error, "no actor #{user} in the store - run `amic crawl` first"}

        {:ok, graph} ->
          candidates =
            case AmicCore.Rank.Walk.rank(graph, user, limit: limit, langs: langs) do
              {:ok, c} -> c
              _ -> []
            end

          explanation =
            AmicCore.Explain.why_not(graph, user, actor,
              langs: langs,
              candidates: candidates,
              limit: limit
            )

          print_why_not(user, explanation)
          :ok
      end
    end
  end

  defp print_why_not(user, %{suggested?: true, message: message}) do
    IO.puts("For #{user}: #{message}")
  end

  defp print_why_not(user, %{reason: reason, message: message}) do
    IO.puts("For #{user}: not suggested (#{reason})")
    IO.puts("  #{message}")
  end

  defp print_reciprocal(user, results) do
    if results == [] do
      IO.puts("Nobody follows #{user} without being followed back.")
    else
      IO.puts("Reciprocal follows for #{user} (they follow you, you do not follow back):\n")

      results
      |> Enum.with_index(1)
      |> Enum.each(fn {{actor, score, reasons}, i} ->
        IO.puts("  #{i}. #{actor}  (score #{Float.round(score, 4)})")
        Enum.each(reasons, fn r -> IO.puts("       - #{r}") end)
      end)
    end
  end

  # Instance health: which hosts are worth suggesting from? Derived from crawl
  # evidence rather than uptime probes, to avoid generating unprompted traffic.
  defp health(argv) do
    with {:ok, opts} <- parse(argv) do
      limit = opts |> Map.get("limit", "20") |> String.to_integer()

      case AmicStore.InstanceHealth.report() do
        [] ->
          IO.puts("No instance health data yet — crawl something first.")

        rows ->
          IO.puts(String.pad_trailing("host", 34) <> String.pad_trailing("score", 8) <> "actors")

          rows
          |> Enum.take(limit)
          |> Enum.each(fn row ->
            IO.puts(
              String.pad_trailing(row.host, 34) <>
                String.pad_trailing(Float.to_string(Float.round(row.score, 2)), 8) <>
                to_string(row.actors)
            )
          end)
      end

      :ok
    end
  end

  # Budget visibility: "how much of this host's allowance is left?" without
  # querying Postgres by hand.
  defp budget(argv) do
    with {:ok, opts} <- parse(argv) do
      cond do
        Map.has_key?(opts, "reset") ->
          host = Map.fetch!(opts, "reset")
          :ok = AmicStore.CrawlBudget.reset(host)
          IO.puts("Reset budget for #{host}.")
          :ok

        Map.has_key?(opts, "host") ->
          host = Map.fetch!(opts, "host")
          IO.puts(format_status(AmicStore.CrawlBudget.status(host)))
          :ok

        true ->
          IO.puts(AmicStore.CrawlBudget.summary())
          :ok
      end
    end
  end

  defp format_status(s) do
    """
    #{s.host}
      used:      #{s.used}
      limit:     #{s.limit}
      remaining: #{s.remaining}#{if s.exhausted, do: "  (EXHAUSTED)", else: ""}
    """
  end

  defp print_suggestions(user, results) do
    if results == [] do
      IO.puts("No suggestions for #{user}.")
    else
      IO.puts("Suggestions for #{user}:\n")

      results
      |> Enum.with_index(1)
      |> Enum.each(fn {{actor, score, reasons}, i} ->
        IO.puts("  #{i}. #{actor}  (score #{Float.round(score, 4)})")
        Enum.each(reasons, fn r -> IO.puts("       - #{r}") end)
      end)
    end
  end

  # --- helpers --------------------------------------------------------------

  defp split_langs(""), do: []
  defp split_langs(s), do: s |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

  defp load_graph(path) do
    with {:ok, body} <- File.read(path),
         {:ok, map} <- Jason.decode(body) do
      {:ok, Synthetic.from_map(map)}
    else
      {:error, reason} -> {:error, "could not load #{path}: #{inspect(reason)}"}
    end
  end

  @option_switches [
    graph: :string,
    user: :string,
    from: :string,
    to: :string,
    out: :string,
    actors: :string,
    seed: :string,
    depth: :string,
    max_actors: :string,
    limit: :string,
    langs: :string,
    actor: :string,
    host: :string,
    reset: :string,
    communities: :boolean,
    enqueue: :boolean,
    help: :boolean
  ]

  defp parse(argv) do
    case OptionParser.parse(argv, strict: @option_switches) do
      {parsed, [], []} ->
        map =
          Map.new(parsed, fn
            {k, true} -> {dash_key(k), "true"}
            {k, false} -> {dash_key(k), "false"}
            {k, v} -> {dash_key(k), v}
          end)

        {:ok, map}

      {_parsed, [extra | _], _invalid} ->
        {:error, "unexpected argument #{inspect(extra)}\n\n" <> usage()}

      {_parsed, _rest, [{flag, _} | _]} ->
        {:error, "invalid or incomplete option #{flag}\n\n" <> usage()}
    end
  end

  defp dash_key(atom), do: atom |> Atom.to_string() |> String.replace("_", "-")

  defp fetch(opts, key) do
    case Map.fetch(opts, key) do
      {:ok, value} -> {:ok, value}
      :error -> {:error, "missing required flag --#{key}\n\n" <> usage()}
    end
  end
end
