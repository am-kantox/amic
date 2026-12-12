defmodule AmicCore.Synthetic do
  @moduledoc """
  Deterministic synthetic graph generator.

  Phase 0's deliverable is `amic suggest --graph fixture.json --user alice` on
  fake data. This module produces that fake data, and it is also what the
  property tests run against.

  Generation is **reproducible**: the same `:seed` and `:actors` always produce
  the same graph. That lets tests assert exact scores and lets fixtures be
  regenerated on demand instead of committed as large JSON blobs.

  The generator models the three layers deliberately:

    * a social layer with a few hubs (realistic follow distributions are
      heavy-tailed, not uniform)
    * a semantic layer where actors cluster into topic groups
    * an interaction layer with sparse replies and boosts
  """

  alias AmicCore.Graph

  @topics ~w(rust elixir fediverse lisp music cooking photography math)
  @langs ~w(en ca es fr de)

  @doc """
  Build a synthetic graph.

  ## Options

    * `:actors` — number of actors to generate (default `50`)
    * `:seed` — RNG seed for reproducibility (default `42`)
    * `:follow_probability` — base edge probability (default `0.06`)
    * `:hubs` — number of hub actors with extra reach (default `3`)
    * `:interaction_ratio` — fraction of social edges that also get an
      interaction edge (default `0.25`)
  """
  @spec build(keyword()) :: Graph.t()
  def build(opts \\ []) do
    count = Keyword.get(opts, :actors, 50)
    seed = Keyword.get(opts, :seed, 42)
    follow_p = Keyword.get(opts, :follow_probability, 0.06)
    hubs = Keyword.get(opts, :hubs, 3)
    interaction_ratio = Keyword.get(opts, :interaction_ratio, 0.25)

    :rand.seed(:exsss, {seed, seed + 1, seed + 2})

    ids = Enum.map(1..count, &"actor#{&1}")
    hub_ids = Enum.take(ids, hubs)

    graph =
      ids
      |> Enum.reduce(Graph.new(), fn id, acc ->
        Graph.put_actor(acc, %Graph.Actor{
          id: id,
          host: "instance#{rem(index_of(id), 4)}.example",
          langs: [Enum.random(@langs)],
          topics: topic_vector()
        })
      end)

    graph
    |> add_social_edges(ids, hub_ids, follow_p, interaction_ratio)
    |> add_semantic_edges(ids)
  end

  defp index_of("actor" <> n), do: String.to_integer(n)

  defp topic_vector do
    @topics
    |> Enum.filter(fn _ -> :rand.uniform() < 0.35 end)
    |> case do
      [] -> %{Enum.random(@topics) => 1.0}
      topics -> Map.new(topics, fn t -> {t, :rand.uniform()} end)
    end
  end

  defp add_social_edges(graph, ids, hub_ids, follow_p, interaction_ratio) do
    Enum.reduce(ids, graph, fn from, acc ->
      Enum.reduce(ids, acc, fn to, inner ->
        cond do
          from == to ->
            inner

          :rand.uniform() < follow_p or (to in hub_ids and :rand.uniform() < 0.3) ->
            inner = Graph.add_edge(inner, from, to, :social)

            if :rand.uniform() < interaction_ratio do
              Graph.add_edge(inner, from, to, :interaction, 0.5)
            else
              inner
            end

          true ->
            inner
        end
      end)
    end)
  end

  defp add_semantic_edges(graph, ids) do
    # Actors sharing a dominant topic get a weak semantic edge, so the walk can
    # reach people you have no social path to.
    Enum.reduce(ids, graph, fn from, acc ->
      from_topics = Map.keys(acc.actors[from].topics)

      Enum.reduce(ids, acc, fn to, inner ->
        if from != to and shares_topic?(inner, from, to, from_topics) do
          Graph.add_edge(inner, from, to, :semantic, 0.25)
        else
          inner
        end
      end)
    end)
  end

  defp shares_topic?(graph, _from, to, from_topics) do
    Enum.any?(Map.keys(graph.actors[to].topics), &(&1 in from_topics))
  end

  @doc """
  Render a graph as a JSON-encodable map.

  Shape matches what `amic_cli` reads from `--graph`.
  """
  @spec to_map(Graph.t()) :: map()
  def to_map(%Graph{} = graph) do
    %{
      "layer_weights" => Map.new(graph.layer_weights, fn {k, v} -> {to_string(k), v} end),
      "actors" =>
        graph.actors
        |> Enum.sort_by(fn {id, _} -> id end)
        |> Enum.map(fn {_id, actor} ->
          %{
            "id" => actor.id,
            "host" => actor.host,
            "langs" => actor.langs,
            "topics" => actor.topics,
            "discoverable" => actor.discoverable,
            "opted_out" => actor.opted_out,
            "active" => actor.active?
          }
        end),
      "edges" =>
        graph.edges
        |> Enum.sort_by(fn {{from, to}, _} -> {from, to} end)
        |> Enum.map(fn {{from, to}, edge} ->
          %{
            "from" => from,
            "to" => to,
            "weight" => edge.weight,
            "layers" => Map.new(edge.layers, fn {k, v} -> {to_string(k), v} end)
          }
        end)
    }
  end

  @doc """
  Parse a JSON-encodable map (as produced by `to_map/1`) back into a graph.
  """
  @spec from_map(map()) :: Graph.t()
  def from_map(map) do
    layer_weights =
      map
      |> Map.get("layer_weights", %{})
      |> Map.new(fn {k, v} -> {String.to_existing_atom(k), v} end)

    graph = %Graph{actors: %{}, edges: %{}, layer_weights: layer_weights}

    graph =
      map
      |> Map.get("actors", [])
      |> Enum.reduce(graph, fn a, acc ->
        Graph.put_actor(acc, %Graph.Actor{
          id: a["id"],
          host: a["host"],
          langs: a["langs"] || [],
          topics: a["topics"] || %{},
          discoverable: Map.get(a, "discoverable", true),
          opted_out: Map.get(a, "opted_out", false),
          active?: Map.get(a, "active", true)
        })
      end)

    map
    |> Map.get("edges", [])
    |> Enum.reduce(graph, fn e, acc ->
      layers = Map.new(e["layers"] || %{}, fn {k, v} -> {String.to_existing_atom(k), v} end)
      Graph.put_edge(acc, e["from"], e["to"], layers)
    end)
  end
end
