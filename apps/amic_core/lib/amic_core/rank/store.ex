defmodule AmicCore.Rank.Store do
  @moduledoc """
  A graph held in Rust, queried without per-call conversion.

  ## Why this exists

  `AmicCore.Rank.Nif.rank/4` takes the graph as an argument, so the graph
  crosses the BEAM/NIF boundary on every call. Measurement showed the
  Elixir-side conversion dominates: building 60k tuples costs ~300ms while the
  Rust computation is ~3.6ms. That is why the plain NIF is *slower* than pure
  Elixir above roughly 2000 actors, and why it is not enabled by default.

  This module is the shape where Rust wins: the graph is converted **once** at
  build time, and every subsequent query skips conversion entirely.

  ## When to use it

  Worth it when the same graph is queried many times — a nightly batch that ranks
  every actor, or a long-lived process serving repeated requests. For a single
  query, building the store costs more than it saves.

  ## Fallback

  `available?/0` reports whether the shared library loaded. `rank/3` returns
  `{:error, :nif_not_available}` rather than silently substituting a different
  engine, so a caller that asked for the store knows it did not get one.
  """

  alias AmicCore.Graph
  alias AmicCore.Rank.Nif

  @doc """
  Whether the store functions are available.

  Probes by building a one-node store, which is the cheapest call that exercises
  the resource machinery.
  """
  @spec available?() :: boolean()
  def available? do
    try do
      store = Nif.build_store(["probe"], [])
      match?({:ok, _}, Nif.store_rank(store, 0, %Nif.Opts{limit: 1}))
    rescue
      ErlangError -> false
    end
  end

  @doc """
  Build a store from a graph.

  Interns actor ids to indices once; every later query uses the indices.
  """
  @spec from_graph(Graph.t()) :: {:ok, reference()} | {:error, :nif_not_available}
  def from_graph(%Graph{} = graph) do
    if available?() do
      ids = graph.actors |> Map.keys() |> Enum.sort()
      index = ids |> Enum.with_index() |> Map.new()
      {:ok, Nif.build_store(ids, adjacency_tuples(graph, index))}
    else
      {:error, :nif_not_available}
    end
  end

  # One pass over the out-index, emitting `{from, to, weight}` triples.
  defp adjacency_tuples(graph, index) do
    Enum.reduce(graph.out_index, [], fn {from, neighbours}, acc ->
      case Map.fetch(index, from) do
        :error ->
          acc

        {:ok, from_i} ->
          Enum.reduce(neighbours, acc, fn {to, weight}, inner ->
            case Map.fetch(index, to) do
              {:ok, to_i} -> [{from_i, to_i, weight} | inner]
              :error -> inner
            end
          end)
      end
    end)
  end

  @doc """
  Rank from a store.

  `seed` is an actor id, resolved to an index before the call so the query does
  no string work.
  """
  @spec rank(reference(), String.t(), keyword()) ::
          {:ok, [{String.t(), float()}]} | {:error, term()}
  def rank(store, seed, opts \\ []) do
    case Nif.store_index_of(store, seed) do
      nil ->
        {:error, {:unknown_seed, seed}}

      seed_index ->
        graph = Keyword.get(opts, :graph)
        limit = max(Keyword.get(opts, :limit, 200), 0)

        followed =
          if graph && Keyword.get(opts, :exclude_followed, false) do
            Graph.out_neighbours(graph, seed, :social)
          else
            []
          end

        raw_limit = if graph, do: Nif.store_size(store), else: limit

        nif_opts = %Nif.Opts{
          limit: raw_limit,
          restart: Keyword.get(opts, :restart, 0.15),
          iterations: Keyword.get(opts, :iterations, 20),
          tolerance: Keyword.get(opts, :tolerance, 1.0e-6),
          exclude: resolve_excludes(store, Keyword.get(opts, :exclude, []) ++ followed),
          prune_ratio: Application.get_env(:amic_core, :walk_prune_ratio, 1.0e-3)
        }

        case Nif.store_rank(store, seed_index, nif_opts) do
          {:ok, results} ->
            mapped = Enum.map(results, fn {i, score} -> {Nif.store_id_at(store, i), score} end)
            {:ok, maybe_filter_domain(mapped, graph, opts, limit)}

          {:error, {:unknown_seed, _}} ->
            {:error, {:unknown_seed, seed}}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp maybe_filter_domain(results, nil, _opts, limit), do: Enum.take(results, limit)

  defp maybe_filter_domain(results, %Graph{} = graph, opts, limit) do
    langs = Keyword.get(opts, :langs, [])
    subjects = Keyword.get(opts, :subjects, [])

    results
    |> Enum.filter(fn {actor, _} -> Graph.suggestable?(graph, actor) end)
    |> Enum.filter(fn {actor, _} -> lang_match?(graph, actor, langs) end)
    |> Enum.filter(fn {actor, _} -> subject_match?(graph, actor, subjects) end)
    |> Enum.take(limit)
  end

  defp lang_match?(_graph, _actor, []), do: true

  defp lang_match?(graph, actor, langs) do
    normalised = Enum.map(langs, &String.downcase/1)

    case Map.get(graph.actors, actor) do
      nil ->
        false

      %Graph.Actor{langs: actor_langs} ->
        Enum.any?(actor_langs, fn al ->
          al_down = String.downcase(al)
          al_primary = al_down |> String.split("-", parts: 2) |> hd()
          Enum.any?(normalised, fn rl -> rl == al_down or rl == al_primary end)
        end)
    end
  end

  defp subject_match?(_graph, _actor, []), do: true

  defp subject_match?(graph, actor, subjects) do
    case Map.get(graph.actors, actor) do
      nil -> false
      %Graph.Actor{topics: topics} when map_size(topics) == 0 -> true
      %Graph.Actor{topics: topics} -> Enum.any?(subjects, &Map.has_key?(topics, &1))
    end
  end

  defp resolve_excludes(store, exclude) do
    exclude
    |> Enum.map(&Nif.store_index_of(store, &1))
    |> Enum.reject(&is_nil/1)
  end

  @doc "Node count of a store."
  @spec size(reference()) :: non_neg_integer()
  def size(store), do: Nif.store_size(store)

  @doc "Edge count of a store."
  @spec edge_count(reference()) :: non_neg_integer()
  def edge_count(store), do: Nif.store_edges(store)
end
