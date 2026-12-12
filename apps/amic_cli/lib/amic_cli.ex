defmodule AmicCli do
  @moduledoc """
  Command-line interface for Amic.

  Phase 0 ships two verbs that operate on a graph fixture:

      amic suggest --graph fixture.json --user actor1
      amic explain --graph fixture.json --from actor1 --to actor2

  Later phases add `amic crawl` (Phase 1) without changing these two.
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
  def run(["suggest" | rest]), do: suggest(rest)
  def run(["explain" | rest]), do: explain(rest)
  def run(["generate" | rest]), do: generate(rest)
  def run([]), do: {:error, usage()}
  def run([other | _]), do: {:error, "unknown command #{inspect(other)}\n\n" <> usage()}

  defp usage do
    """
    Usage:
      amic suggest  --graph FILE --user ID [--limit N] [--langs ca,en]
      amic explain  --graph FILE --from ID --to ID
      amic generate --out FILE [--actors N] [--seed N]
    """
  end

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

      :ok
    end
  end

  defp generate(argv) do
    with {:ok, opts} <- parse(argv),
         {:ok, out} <- fetch(opts, "out") do
      actors = opts |> Map.get("actors", "50") |> String.to_integer()
      seed = opts |> Map.get("seed", "42") |> String.to_integer()

      graph =
        Synthetic.build(actors: actors, seed: seed)
        |> Synthetic.to_map()

      File.write!(out, Jason.encode!(graph, pretty: true))
      IO.puts("Wrote #{Graph.size(Synthetic.build(actors: actors, seed: seed))} actors to #{out}")
      :ok
    end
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

  # --- minimal flag parsing --------------------------------------------------

  defp parse(argv) do
    {:ok, do_parse(argv, %{})}
  end

  defp do_parse([], acc), do: acc
  defp do_parse(["--" <> key, value | rest], acc), do: do_parse(rest, Map.put(acc, key, value))
  defp do_parse(["--" <> key | rest], acc), do: do_parse(rest, Map.put(acc, key, "true"))

  defp fetch(opts, key) do
    case Map.fetch(opts, key) do
      {:ok, value} -> {:ok, value}
      :error -> {:error, "missing required flag --#{key}\n\n" <> usage()}
    end
  end
end
