defmodule AmicCore.Rank.Auto do
  @moduledoc """
  Ranking engine that uses the Rust NIF when available and the pure-Elixir walk
  otherwise.

  This is the payoff of the `AmicCore.Rank.Engine` boundary designed in Phase 0:
  the accelerator is a configuration detail, not an architectural change. Nothing
  outside this module knows which implementation ran.

  ## Selection

    * `:engine` config on `:amic_core` — `:auto` (default), `:nif`, or `:elixir`
    * `:auto` prefers the **Elixir** engine, because measurement showed the NIF
      is slower end-to-end (see below)
    * `:nif` forces the NIF and **fails loudly** if the library is missing,
      because an operator who asked for it wants to know it is not there

  ## Why `:auto` does not pick the NIF

  The NIF computes the walk in 3.6ms where Elixir takes ~80ms on a 20k-actor
  graph — a 20x win on the algorithm. But the graph must cross the BEAM/NIF
  boundary on every call, and building 60k tuples in Elixir costs ~300ms. The
  NIF is therefore ~4x *slower* end-to-end at that size.

  The NIF only wins on small graphs (under ~2000 actors), where conversion is
  cheap. Since Amic's real graphs are larger, `:auto` stays on Elixir.

  **The NIF would win if the graph lived in Rust** — built once, queried many
  times, never converted per call. That is a different architecture (a Rust-owned
  graph store), not a drop-in accelerator, and is deliberately out of scope here.

  The NIF is kept because it is correct, tested for equivalence, and useful for
  small graphs and as the foundation for that future architecture.
  """

  @behaviour AmicCore.Rank.Engine

  alias AmicCore.Graph
  alias AmicCore.Rank.{Nif, Walk}

  @doc """
  Which engine will actually run.
  """
  @spec engine() :: :nif | :elixir
  def engine do
    case Application.get_env(:amic_core, :engine, :auto) do
      :elixir -> :elixir
      :nif -> :nif
      :auto -> auto_engine()
      _ -> auto_engine()
    end
  end

  # Measurement, not preference: the NIF loses end-to-end above ~2000 actors
  # because graph conversion dominates. See the moduledoc.
  defp auto_engine, do: :elixir

  @impl true
  def rank(%Graph{} = graph, seed, opts \\ []) when is_binary(seed) do
    case engine() do
      :nif -> rank_nif(graph, seed, opts)
      :elixir -> Walk.rank(graph, seed, opts)
    end
  end

  defp rank_nif(graph, seed, opts) do
    if Nif.available?() do
      do_rank_nif(graph, seed, opts)
    else
      # Asked for the NIF explicitly and it is not there: do not silently
      # substitute a slower engine.
      {:error, :nif_not_available}
    end
  end

  defp do_rank_nif(graph, seed, opts) do
    # Intern actor ids to integers before crossing the boundary.
    #
    # The first version built 30k `%Nif.Edge{}` structs and cost 289ms of
    # boundary conversion against 2ms of actual computation. Integer tuples are
    # far cheaper to encode, but the dominant cost was still building the list.
    #
    # The out-index is already a per-node adjacency list, so it is walked
    # directly rather than re-derived from the edge map: one pass, no
    # intermediate structs.
    node_ids = graph.actors |> Map.keys() |> Enum.sort()
    index = node_ids |> Enum.with_index() |> Map.new()

    case Map.fetch(index, seed) do
      :error ->
        {:error, {:unknown_seed, seed}}

      {:ok, seed_index} ->
        edges = adjacency_tuples(graph, index)

        followed =
          if Keyword.get(opts, :exclude_followed, false) do
            Graph.out_neighbours(graph, seed, :social)
          else
            []
          end

        excluded =
          (Keyword.get(opts, :exclude, []) ++ followed)
          |> Enum.map(&Map.get(index, &1))
          |> Enum.reject(&is_nil/1)

        # Do not truncate to `:limit` in Rust before Elixir domain filtering
        # (suggestable?, langs, subjects), otherwise filtered-out nodes starve
        # the result count compared to `Walk.rank/3`.
        nif_opts = %Nif.Opts{
          limit: length(node_ids),
          restart: Keyword.get(opts, :restart, 0.15),
          iterations: Keyword.get(opts, :iterations, 20),
          tolerance: Keyword.get(opts, :tolerance, 1.0e-6),
          exclude: excluded,
          prune_ratio: prune_ratio()
        }

        case Nif.rank(length(node_ids), edges, seed_index, nif_opts) do
          {:ok, results} ->
            # The NIF knows nothing about Amic's domain rules, so they are
            # applied here exactly as Walk does.
            {:ok, filter(results, List.to_tuple(node_ids), graph, seed, opts)}

          {:error, {:unknown_seed, _}} ->
            {:error, {:unknown_seed, seed}}

          {:error, {:invalid_restart, value}} ->
            {:error, {:invalid_restart, value}}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  # Walk the out-index once, emitting `{from, to, weight}` triples.
  #
  # A comprehension over `graph.edges` was 289ms for 30k edges; this is
  # materially cheaper because it does no map lookups per edge.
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

  defp filter(results, node_tuple, graph, seed, opts) do
    followed =
      if Keyword.get(opts, :exclude_followed, false) do
        Graph.out_neighbours(graph, seed, :social)
      else
        []
      end

    exclude = MapSet.new([seed | Keyword.get(opts, :exclude, [])] ++ followed)
    langs = Keyword.get(opts, :langs, [])
    subjects = Keyword.get(opts, :subjects, [])
    limit = max(Keyword.get(opts, :limit, 200), 0)

    results
    |> Enum.map(fn {i, score} -> {elem(node_tuple, i), score} end)
    |> Enum.reject(fn {actor, _} -> MapSet.member?(exclude, actor) end)
    |> Enum.filter(fn {actor, _} -> Graph.suggestable?(graph, actor) end)
    |> Enum.filter(fn {actor, _} -> lang_match?(graph, actor, langs) end)
    |> Enum.filter(fn {actor, _} -> subject_match?(graph, actor, subjects) end)
    |> Enum.take(limit)
  end

  defp lang_match?(_graph, _actor, []), do: true

  defp lang_match?(graph, actor, langs) do
    normalised_req = Enum.map(langs, &String.downcase/1)

    case Map.get(graph.actors, actor) do
      nil ->
        false

      %Graph.Actor{langs: actor_langs} ->
        Enum.any?(actor_langs, fn al ->
          al_down = String.downcase(al)
          al_primary = al_down |> String.split("-", parts: 2) |> hd()

          Enum.any?(normalised_req, fn rl ->
            rl == al_down or rl == al_primary
          end)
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

  defp prune_ratio do
    Application.get_env(:amic_core, :walk_prune_ratio, 1.0e-3)
  end
end
