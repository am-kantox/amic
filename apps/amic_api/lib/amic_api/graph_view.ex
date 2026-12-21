defmodule AmicApi.GraphView do
  @moduledoc """
  Builds the complete view of one actor's graph for external clients.

  A GUI needs more than a ranked list: it needs the *shape* of the neighbourhood
  to draw, plus the three suggestion modes side by side. Assembling that from
  four separate endpoints would mean four round-trips and four graph loads.

  This module produces one payload containing:

    * **nodes** — the actors in the neighbourhood, with what a client needs to
      render them (label, host, languages, topics, flags)
    * **edges** — directed follows with their weighted layers
    * **suggestions** — the ordinary ranked list
    * **bridges** — echo-chamber-breaking candidates
    * **reciprocal** — accounts that already follow, not followed back
    * **stats** — counts, so a client can show "12 actors, 34 connections"

  ## Size bounds

  A neighbourhood can be large. Nodes and edges are capped so the payload stays
  renderable; the caps are generous enough for a typical depth-2 neighbourhood
  and documented so a client knows when it is seeing a subset.
  """

  alias AmicCore.{Bridge, Graph, Reciprocity, Score}
  alias AmicCore.Rank.Walk
  alias AmicStore.GraphLoader

  @default_node_limit 500
  @default_edge_limit 2_000
  @default_suggestion_limit 10
  @max_profile_backfill_per_graph 15

  @doc """
  Build the view for `ap_id`.

  ## Options

    * `:langs` — language filter, applied to suggestions
    * `:depth` — neighbourhood depth (default `2`)
    * `:aggregator` — the aggregator actor id
    * `:node_limit`, `:edge_limit` — payload caps
  """
  @spec build(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def build(ap_id, opts \\ []) do
    depth = Keyword.get(opts, :depth, 2)
    langs = Keyword.get(opts, :langs, [])

    case GraphLoader.load_neighbourhood(ap_id, depth) do
      {:error, :not_found} ->
        {:error, :not_found}

      {:ok, graph} ->
        safe_mark_crawl_root(ap_id)

        payload = %{
          "personOfInterest" => ap_id,
          "generatedAt" => DateTime.to_iso8601(DateTime.utc_now()),
          "stats" => stats(graph),
          "nodes" => nodes(graph, ap_id, opts),
          "edges" => edges(graph, opts),
          "suggestions" => suggestions(graph, ap_id, langs, opts),
          "bridges" => bridges(graph, ap_id, langs, opts),
          "reciprocal" => reciprocal(graph, ap_id, langs, opts)
        }

        maybe_enqueue_nodes(payload["nodes"], opts)
        {:ok, payload}
    end
  end

  defp safe_mark_crawl_root(ap_id) do
    _ = AmicCrawl.Store.Ecto.set_crawl_circle(ap_id, 0)
    :ok
  rescue
    _ -> :ok
  end

  # Any account that appears on a graph is queued for crawl + summary when it
  # has no topics yet or no summary younger than the cache TTL. Deduplication
  # is Oban's `unique: [period: 3_600, fields: [:args]]` on `ProfileActor`.
  defp maybe_enqueue_nodes(nodes, opts) do
    enqueuer =
      case Keyword.get(opts, :profile_enqueue) do
        fun when is_function(fun, 1) ->
          fun

        nil ->
          if AmicApi.AutoCrawl.enabled?() do
            fn ap_id ->
              Oban.insert(AmicCrawl.Worker.ProfileActor.new_job(ap_id, priority: 1))
            end
          else
            nil
          end
      end

    if enqueuer do
      nodes
      |> Enum.filter(&needs_profile?/1)
      |> Enum.take(@max_profile_backfill_per_graph)
      |> Enum.each(&safe_enqueue(enqueuer, &1["id"]))
    end

    :ok
  end

  defp safe_enqueue(enqueuer, id) do
    enqueuer.(id)
  rescue
    _ -> :ok
  end

  defp needs_profile?(%{"seed" => true}), do: false

  defp needs_profile?(node) do
    topics = node["topics"] || []

    topics == [] or not AmicCrawl.ContentSummary.summary_fresh?(node["id"])
  rescue
    _ -> false
  end

  defp stats(graph) do
    %{
      "actors" => Graph.size(graph),
      "edges" => Graph.edge_count(graph),
      "hosts" => graph.actors |> Map.values() |> Enum.map(& &1.host) |> Enum.uniq() |> length()
    }
  end

  defp nodes(graph, ap_id, opts) do
    limit = Keyword.get(opts, :node_limit, @default_node_limit)

    graph.actors
    |> Enum.sort_by(fn {id, _} -> id end)
    |> Enum.take(limit)
    |> Enum.map(fn {id, actor} ->
      %{
        "id" => id,
        "label" => label(actor, id),
        "host" => actor.host,
        "langs" => actor.langs,
        "topics" => Enum.sort(Map.keys(actor.topics)),
        "seed" => id == ap_id,
        "suggestable" => Graph.suggestable?(graph, id)
      }
    end)
  end

  defp label(actor, id) do
    if is_binary(actor.id) and actor.id != "" do
      Path.basename(id)
    else
      id
    end
  end

  defp edges(graph, opts) do
    limit = Keyword.get(opts, :edge_limit, @default_edge_limit)

    graph.edges
    |> Enum.sort_by(fn {{from, to}, _} -> {from, to} end)
    |> Enum.take(limit)
    |> Enum.map(fn {{from, to}, edge} ->
      %{
        "from" => from,
        "to" => to,
        "weight" => Float.round(edge.weight, 4),
        "layers" => Map.new(edge.layers, fn {k, v} -> {to_string(k), Float.round(v, 4)} end)
      }
    end)
  end

  defp suggestions(graph, ap_id, langs, opts) do
    limit = Keyword.get(opts, :suggestion_limit, @default_suggestion_limit)

    case Walk.rank(graph, ap_id, limit: 200, langs: langs) do
      {:ok, candidates} ->
        graph
        |> Score.rerank(ap_id, candidates, limit: limit, instance_health: %{})
        |> Enum.map(fn {actor, score, reasons} ->
          %{"actor" => actor, "score" => rounded(score), "reasons" => reasons}
        end)

      _ ->
        []
    end
  end

  defp bridges(graph, ap_id, langs, opts) do
    limit = Keyword.get(opts, :suggestion_limit, @default_suggestion_limit)

    graph
    |> Bridge.suggest(ap_id, limit: limit, langs: langs)
    |> Enum.map(fn {actor, score, reasons} ->
      %{"actor" => actor, "score" => rounded(score), "reasons" => reasons}
    end)
  end

  defp reciprocal(graph, ap_id, langs, opts) do
    limit = Keyword.get(opts, :suggestion_limit, @default_suggestion_limit)

    graph
    |> Reciprocity.suggest(ap_id, limit: limit, langs: langs)
    |> Enum.map(fn {actor, score, reasons} ->
      %{"actor" => actor, "score" => rounded(score), "reasons" => reasons}
    end)
  end

  # `round/1` would shadow `Kernel.round/1`; this is a display helper, so name it
  # for what it does.
  defp rounded(value) when is_number(value), do: Float.round(value / 1, 4)
  defp rounded(_), do: 0.0
end
