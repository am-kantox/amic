defmodule AmicCore.Graph do
  @moduledoc """
  Pure, I/O-free representation of the layered Amic graph.

  Three layers are unioned into a single weighted adjacency structure:

    * **L0 — Social**   `follows` (directed; `mutual?` derived)
    * **L1 — Semantic** `posts_about` (actor -> topic, weighted)
    * **L2 — Interaction** `replied_to` / `boosted` / `mentioned`

  Everything in this module is a pure function over plain data, so it can be
  property-tested and, if profiling ever demands it, reimplemented in Rust
  behind the same shape.

  ## Representation

  The graph is an `%AmicCore.Graph{}` with:

    * `actors` — `%{actor_id => %Actor{}}`
    * `edges`  — `%{{from, to} => %Edge{}}` (collapsed, weight-summed)
    * `layer_weights` — how much each layer contributes to the walk

  Actor ids are opaque binaries (in production, ActivityPub ids).
  """

  defmodule Actor do
    @moduledoc "A person in the graph."
    @enforce_keys [:id]
    defstruct id: nil,
              host: nil,
              langs: [],
              topics: %{},
              content_summary: nil,
              discoverable: true,
              opted_out: false,
              active?: true

    @type t :: %__MODULE__{
            id: binary(),
            host: binary() | nil,
            langs: [binary()],
            topics: %{binary() => float()},
            content_summary: binary() | nil,
            discoverable: boolean(),
            opted_out: boolean(),
            active?: boolean()
          }
  end

  defmodule Edge do
    @moduledoc """
    A directed relationship between two actors.

    `layers` accumulates the per-layer weights that produced this edge, so the
    ranking can explain *why* an edge exists.
    """
    @enforce_keys [:from, :to]
    defstruct from: nil, to: nil, layers: %{}, weight: 0.0

    @type t :: %__MODULE__{
            from: binary(),
            to: binary(),
            layers: %{atom() => float()},
            weight: float()
          }
  end

  defstruct actors: %{},
            edges: %{},
            out_index: %{},
            in_index: %{},
            layer_weights: %{social: 1.0, semantic: 0.6, interaction: 0.8}

  @type t :: %__MODULE__{
          actors: %{binary() => Actor.t()},
          edges: %{{binary(), binary()} => Edge.t()},
          out_index: %{binary() => [{binary(), float()}]},
          in_index: %{binary() => [binary()]},
          layer_weights: %{atom() => float()}
        }

  @doc "An empty graph."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "Add an actor. Later calls with the same id merge fields."
  @spec put_actor(t(), Actor.t() | keyword()) :: t()
  def put_actor(%__MODULE__{} = g, %Actor{} = actor) do
    %{g | actors: Map.put(g.actors, actor.id, actor)}
  end

  def put_actor(%__MODULE__{} = g, attrs) when is_list(attrs) do
    put_actor(g, struct!(Actor, attrs))
  end

  @doc """
  Add directed weight on `from -> to` for a given layer.

  Duplicate calls accumulate, so a user who both follows and replies to someone
  gets a stronger edge than one who merely follows.

  Adjacency indexes are updated alongside the edge map, so neighbour lookups are
  O(degree) rather than O(edges). The ranking walk calls `out_edges/2` once per
  node per iteration; without the index that is O(V·E) per iteration, which is
  quadratic in the edge count and dominates everything else.
  """
  @spec add_edge(t(), binary(), binary(), atom(), float()) :: t()
  def add_edge(%__MODULE__{} = g, from, to, layer, weight \\ 1.0)
      when is_binary(from) and is_binary(to) and is_atom(layer) and is_number(weight) do
    key = {from, to}

    edge =
      case Map.get(g.edges, key) do
        nil -> %Edge{from: from, to: to}
        existing -> existing
      end

    layers = Map.update(edge.layers, layer, weight, &(&1 + weight))
    weight = total_weight(layers, g.layer_weights)

    g
    |> put_in([Access.key(:edges), key], %{edge | layers: layers, weight: weight})
    |> index_edge(from, to, weight, edge.layers == %{})
  end

  # A brand-new edge is appended to both indexes; an existing edge only needs
  # its weight refreshed in the out-index.
  defp index_edge(g, from, to, weight, is_new) do
    out = Map.get(g.out_index, from, [])

    out =
      if is_new do
        [{to, weight} | out]
      else
        List.keyreplace(out, to, 0, {to, weight})
      end

    in_index =
      if is_new do
        Map.update(g.in_index, to, [from], &[from | &1])
      else
        g.in_index
      end

    %{g | out_index: Map.put(g.out_index, from, out), in_index: in_index}
  end

  defp total_weight(layers, layer_weights) do
    Enum.reduce(layers, 0.0, fn {layer, w}, acc ->
      acc + w * Map.get(layer_weights, layer, 1.0)
    end)
  end

  @doc """
  Insert an edge directly with a pre-computed layer map.

  Unlike `add_edge/5` this replaces rather than accumulates, which is what
  deserialisation needs.
  """
  @spec put_edge(t(), binary(), binary(), %{atom() => float()}) :: t()
  def put_edge(%__MODULE__{} = g, from, to, layers) do
    weight = total_weight(layers, g.layer_weights)
    edge = %Edge{from: from, to: to, layers: layers, weight: weight}
    is_new = not Map.has_key?(g.edges, {from, to})

    g
    |> put_in([Access.key(:edges), {from, to}], edge)
    |> index_edge(from, to, weight, is_new)
  end

  @doc "Recompute all edge weights after changing `layer_weights`."
  @spec reweight(t()) :: t()
  def reweight(%__MODULE__{} = g) do
    edges =
      Map.new(g.edges, fn {key, edge} ->
        {key, %{edge | weight: total_weight(edge.layers, g.layer_weights)}}
      end)

    # The out-index caches weights, so it must be rebuilt too.
    out_index =
      Enum.reduce(edges, %{}, fn {{from, to}, edge}, acc ->
        Map.update(acc, from, [{to, edge.weight}], &[{to, edge.weight} | &1])
      end)

    %{g | edges: edges, out_index: out_index}
  end

  @doc "All actors `actor` points at."
  @spec out_neighbours(t(), binary()) :: [binary()]
  def out_neighbours(%__MODULE__{} = g, actor) do
    for {to, _weight} <- Map.get(g.out_index, actor, []), do: to
  end

  @doc "All actors `actor` points at on a specific `layer` (e.g. `:social`)."
  @spec out_neighbours(t(), binary(), atom()) :: [binary()]
  def out_neighbours(%__MODULE__{} = g, actor, layer) when is_atom(layer) do
    for {to, _weight} <- Map.get(g.out_index, actor, []),
        match?(%Edge{layers: %{^layer => _}}, Map.get(g.edges, {actor, to})),
        do: to
  end

  @doc "All actors pointing at `actor`."
  @spec in_neighbours(t(), binary()) :: [binary()]
  def in_neighbours(%__MODULE__{} = g, actor) do
    Map.get(g.in_index, actor, [])
  end

  @doc "All actors pointing at `actor` on a specific `layer` (e.g. `:social`)."
  @spec in_neighbours(t(), binary(), atom()) :: [binary()]
  def in_neighbours(%__MODULE__{} = g, actor, layer) when is_atom(layer) do
    for from <- Map.get(g.in_index, actor, []),
        match?(%Edge{layers: %{^layer => _}}, Map.get(g.edges, {from, actor})),
        do: from
  end

  @doc "Weighted out-edges for `actor` as `[{to, weight}]`."
  @spec out_edges(t(), binary()) :: [{binary(), float()}]
  def out_edges(%__MODULE__{} = g, actor) do
    Map.get(g.out_index, actor, [])
  end

  @doc """
  Is the relationship mutually subscribed?

  Fediverse "friendship" is a mutual subscription; a one-way follow is
  "subscription". Amic treats the two very differently.
  """
  @spec mutual?(t(), binary(), binary()) :: boolean()
  def mutual?(%__MODULE__{} = g, a, b) do
    Map.has_key?(g.edges, {a, b}) and Map.has_key?(g.edges, {b, a})
  end

  @doc """
  Is this actor eligible to appear in suggestions?

  Opted-out, non-discoverable and inactive actors are excluded at query time as
  well as at ingest — opting out must actually remove you from results.
  """
  @spec suggestable?(t(), binary()) :: boolean()
  def suggestable?(%__MODULE__{} = g, actor) do
    case Map.get(g.actors, actor) do
      nil -> false
      %Actor{opted_out: true} -> false
      %Actor{discoverable: false} -> false
      %Actor{active?: false} -> false
      _ -> true
    end
  end

  @doc "Number of actors in the graph."
  @spec size(t()) :: non_neg_integer()
  def size(%__MODULE__{actors: actors}), do: map_size(actors)

  @doc "Number of directed edges in the graph."
  @spec edge_count(t()) :: non_neg_integer()
  def edge_count(%__MODULE__{edges: edges}), do: map_size(edges)
end
