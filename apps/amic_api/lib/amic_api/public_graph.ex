defmodule AmicApi.PublicGraph do
  @moduledoc """
  A public, serialisable view of one actor's neighbourhood.

  This is what `GET /v1/graph/:ap_id` returns: the nodes and edges around a
  person of interest, plus their suggestions, in a shape a browser can render
  directly.

  ## What is exposed

  Only what is already public: actor ids, display names, hosts, languages, and
  the subscription edges between them. Amic adds derived signals — topics and
  suggestion reasons — which are its own work rather than anyone's private data.

  Opted-out and non-discoverable actors are **excluded from the payload**, not
  merely from ranking. A graph endpoint that revealed an opted-out actor's
  position would defeat the opt-out.

  ## Shape

      %{
        "personOfInterest" => ap_id,
        "generatedAt" => iso8601,
        "nodes" => [%{"id", "name", "host", "langs", "topics", "seed"}],
        "edges" => [%{"from", "to", "weight", "layers"}],
        "suggestions" => [%{"actor", "confidence", "reasons"}]
      }

  Deliberately flat: a renderer should not have to walk a nested structure, and
  a flat list is what graph libraries expect.
  """

  alias AmicCore.{Graph, Score, Suggestion}
  alias AmicCore.Rank.Walk

  @default_depth 2
  @default_limit 20

  @doc """
  Build the payload for `ap_id`.

  ## Options

    * `:depth` — neighbourhood hops (default `#{@default_depth}`)
    * `:limit` — max suggestions (default `#{@default_limit}`)
    * `:langs` — language filter
    * `:now` — generation timestamp
  """
  @spec build(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def build(ap_id, opts \\ []) do
    depth = Keyword.get(opts, :depth, @default_depth)
    limit = Keyword.get(opts, :limit, @default_limit)
    langs = Keyword.get(opts, :langs, [])
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    case AmicStore.GraphLoader.load_neighbourhood(ap_id, depth) do
      {:error, :not_found} ->
        {:error, :not_found}

      {:ok, graph} ->
        {:ok, render(graph, ap_id, limit, langs, now)}
    end
  end

  defp render(graph, ap_id, limit, langs, now) do
    visible = visible_actors(graph, ap_id)

    %{
      "personOfInterest" => ap_id,
      "generatedAt" => DateTime.to_iso8601(now),
      "nodes" => nodes(graph, visible, ap_id),
      "edges" => edges(graph, visible),
      "suggestions" => suggestions(graph, ap_id, limit, langs)
    }
  end

  # Only suggestable actors appear in the payload, plus the seed itself (when
  # viewing their own signed graph even if `discoverable: false`). An opted-out
  # actor's position in the graph is itself information they asked us not to
  # publish.
  defp visible_actors(graph, ap_id) do
    graph.actors
    |> Map.keys()
    |> Enum.filter(fn id -> id == ap_id or Graph.suggestable?(graph, id) end)
    |> MapSet.new()
  end

  defp nodes(graph, visible, ap_id) do
    graph.actors
    |> Enum.filter(fn {id, _} -> MapSet.member?(visible, id) end)
    |> Enum.sort_by(fn {id, _} -> id end)
    |> Enum.map(fn {id, actor} ->
      %{
        "id" => id,
        "name" => actor.id |> Path.basename(),
        "host" => actor.host,
        "langs" => actor.langs,
        "topics" => Map.keys(actor.topics) |> Enum.sort(),
        "seed" => id == ap_id
      }
    end)
  end

  defp edges(graph, visible) do
    graph.edges
    |> Enum.filter(fn {{from, to}, _} ->
      MapSet.member?(visible, from) and MapSet.member?(visible, to)
    end)
    |> Enum.sort_by(fn {{from, to}, _} -> {from, to} end)
    |> Enum.map(fn {{from, to}, edge} ->
      %{
        "from" => from,
        "to" => to,
        "weight" => Float.round(edge.weight, 4),
        "layers" => edge.layers |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort()
      }
    end)
  end

  defp suggestions(graph, ap_id, limit, langs) do
    case Walk.rank(graph, ap_id, limit: 200, langs: langs, exclude_followed: true) do
      {:error, _} ->
        []

      {:ok, candidates} ->
        ranked = Score.rerank(graph, ap_id, candidates, limit: 200)
        coll = Suggestion.new(ap_id, ranked, limit: limit)

        Enum.map(coll.items, fn item ->
          %{
            "actor" => item.actor,
            "confidence" => Float.round(item.confidence * 1.0, 4),
            "reasons" => item.reasons
          }
        end)
    end
  end

  @doc """
  Build the payload from an already-loaded graph.

  Exposed so a caller that has the graph in hand — the GUI, a cached response —
  does not reload it.
  """
  @spec from_graph(Graph.t(), String.t(), keyword()) :: map()
  def from_graph(%Graph{} = graph, ap_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, @default_limit)
    langs = Keyword.get(opts, :langs, [])
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    render(graph, ap_id, limit, langs, now)
  end
end
