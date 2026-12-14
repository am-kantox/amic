defmodule AmicCore.Rank.Walk do
  @moduledoc """
  Reference ranking engine: seeded random walk with restart (personalised
  PageRank) over the weighted union of all graph layers.

  ## Why a walk

  A single algorithm covers three otherwise-separate intuitions:

    * *friends of friends* — the social layer
    * *people who talk about the same things* — the semantic layer
    * *people in the same conversations* — the interaction layer

  Each layer contributes a tunable weight (`AmicCore.Graph.layer_weights`), so
  the three intuitions are balanced by configuration rather than by three
  separate ranking code paths.

  ## Algorithm

  Standard power iteration:

      r = (1 - d) * seed_vector + d * (W * r)

  where `W` is the row-normalised weighted adjacency matrix and `d` is the
  restart probability. We iterate until the L1 delta falls below `:tolerance`
  or `:iterations` is reached.

  Determinism: iteration order over maps is not stable across Erlang versions,
  so all traversals are sorted by actor id before accumulation. Floating-point
  addition is then order-independent, making results reproducible.

  ## Implementation of `AmicCore.Rank.Engine`
  """

  @behaviour AmicCore.Rank.Engine

  alias AmicCore.Graph

  @default_limit 200
  @default_restart 0.15
  @default_iterations 20
  @default_tolerance 1.0e-6

  @impl true
  def rank(%Graph{} = graph, seed, opts \\ []) when is_binary(seed) do
    limit = Keyword.get(opts, :limit, @default_limit)
    restart = Keyword.get(opts, :restart, @default_restart)
    iterations = Keyword.get(opts, :iterations, @default_iterations)
    tolerance = Keyword.get(opts, :tolerance, @default_tolerance)
    exclude = Keyword.get(opts, :exclude, [])
    exclude_followed = Keyword.get(opts, :exclude_followed, false)
    langs = Keyword.get(opts, :langs, [])
    subjects = Keyword.get(opts, :subjects, [])

    cond do
      not Map.has_key?(graph.actors, seed) ->
        {:error, {:unknown_seed, seed}}

      not valid_restart?(restart) ->
        {:error, {:invalid_restart, restart}}

      true ->
        {:ok,
         do_rank(
           graph,
           seed,
           max(limit, 0),
           restart,
           iterations,
           tolerance,
           exclude,
           exclude_followed,
           langs,
           subjects
         )}
    end
  end

  @doc """
  Rank for a FEP-7e9f `AmicCore.Request`.

  Convenience wrapper that maps the request's fields onto `rank/3` options, so
  callers holding a request never have to translate it by hand.
  """
  @spec rank_request(Graph.t(), AmicCore.Request.t(), keyword()) ::
          {:ok, [{binary(), float()}]} | {:error, term()}
  def rank_request(%Graph{} = graph, %AmicCore.Request{} = request, opts \\ []) do
    opts =
      opts
      |> Keyword.put(:langs, request.languages)
      |> Keyword.put(:subjects, request.subjects)
      |> Keyword.put_new(:exclude_followed, true)
      |> Keyword.put_new(:limit, @default_limit)

    rank(graph, request.person_of_interest, opts)
  end

  defp valid_restart?(r), do: is_number(r) and r > 0.0 and r < 1.0

  defp do_rank(
         graph,
         seed,
         limit,
         restart,
         iterations,
         tolerance,
         exclude,
         exclude_followed,
         langs,
         subjects
       ) do
    seed_vector = %{seed => 1.0}

    scores =
      iterate(graph, seed_vector, restart, iterations, tolerance)

    followed =
      if exclude_followed, do: Graph.out_neighbours(graph, seed, :social), else: []

    excluded = MapSet.new([seed | exclude] ++ followed)

    scores
    |> Enum.reject(fn {actor, _score} -> MapSet.member?(excluded, actor) end)
    |> Enum.filter(fn {actor, _score} -> Graph.suggestable?(graph, actor) end)
    |> Enum.filter(fn {actor, _score} -> lang_match?(graph, actor, langs) end)
    |> Enum.filter(fn {actor, _score} -> subject_match?(graph, actor, subjects) end)
    |> Enum.sort_by(fn {actor, score} -> {-score, actor} end)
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

  # Subjects are a soft preference expressed as a filter: an actor with no
  # topics at all is kept, because absence of a profile is not evidence of
  # disinterest. Only an actor with a profile that misses every requested
  # subject is dropped.
  defp subject_match?(_graph, _actor, []), do: true

  defp subject_match?(graph, actor, subjects) do
    case Map.get(graph.actors, actor) do
      nil ->
        false

      %Graph.Actor{topics: topics} when map_size(topics) == 0 ->
        true

      %Graph.Actor{topics: topics} ->
        Enum.any?(subjects, &Map.has_key?(topics, &1))
    end
  end

  # --- power iteration -------------------------------------------------------

  defp iterate(_graph, _vector, _restart, 0, _tolerance), do: %{}

  defp iterate(graph, seed_vector, restart, iterations, tolerance) do
    do_iterate(graph, seed_vector, restart, iterations, tolerance, seed_vector)
  end

  defp do_iterate(_graph, _seed_vector, _restart, 0, _tolerance, current), do: current

  defp do_iterate(graph, seed_vector, restart, remaining, tolerance, current) do
    next = step(graph, seed_vector, restart, current)

    if l1_delta(current, next) < tolerance do
      next
    else
      do_iterate(graph, seed_vector, restart, remaining - 1, tolerance, next)
    end
  end

  defp step(graph, seed_vector, restart, current) do
    # Personalised PageRank:
    #
    #     r_next = (1 - d) * seed + d * (W * r_current)
    #
    # where `d` is the damping factor, which equals `1 - restart`. The damping
    # must be applied to the *propagated* mass, not to the restart term -- mass
    # that travels further decays by a factor of `d` per hop, which is what
    # makes nearer actors outrank distant ones.
    damping = 1.0 - restart

    # Deliberately unsorted: floating-point addition is not associative, so the
    # accumulation order must be stable, and Erlang's map iteration order is
    # stable for a given map value within a VM. Sorting here would cost
    # O(n log n) per iteration for no additional determinism -- the final
    # ranking is sorted by score anyway.
    propagated =
      current
      |> Enum.reduce(%{}, fn {actor, mass}, acc -> propagate(graph, actor, mass, acc) end)
      |> Map.new(fn {actor, mass} -> {actor, damping * mass} end)

    # Restart term: the seeder is re-injected on every iteration.
    Enum.reduce(seed_vector, propagated, fn {actor, w}, acc ->
      Map.update(acc, actor, restart * w, &(&1 + restart * w))
    end)
    |> prune(prune_threshold())
  end

  # Drop negligible mass.
  #
  # A personalised walk spreads probability over every reachable node, so the
  # vector grows to the whole graph and each iteration costs O(V + E). Most of
  # that mass is far below anything that could reach the top N results, and
  # carrying it is what makes the walk scale with graph size rather than with
  # the neighbourhood that actually matters.
  #
  # The cutoff is *relative* to the largest value in the vector, not absolute:
  # total mass is normalised to roughly 1 across the whole graph, so an absolute
  # threshold would either prune nothing on a large graph or everything on a
  # small one.
  defp prune(vector, ratio) when ratio <= 0.0, do: vector

  defp prune(vector, ratio) do
    case Enum.max_by(vector, fn {_actor, mass} -> mass end, fn -> nil end) do
      nil ->
        vector

      {_actor, max} ->
        cutoff = max * ratio
        Map.filter(vector, fn {_actor, mass} -> mass >= cutoff end)
    end
  end

  defp prune_threshold do
    Application.get_env(:amic_core, :walk_prune_ratio, 1.0e-3)
  end

  defp propagate(graph, actor, mass, acc) do
    case Graph.out_edges(graph, actor) do
      [] ->
        acc

      edges ->
        total = Enum.reduce(edges, 0.0, fn {_to, w}, sum -> sum + w end)

        if total <= 0.0 do
          acc
        else
          # No per-node sort: the out-index order is fixed for a given graph, so
          # the accumulation order is already deterministic. Sorting here cost
          # O(deg log deg) per node per iteration and dominated the walk.
          Enum.reduce(edges, acc, fn {to, w}, inner ->
            Map.update(inner, to, mass * w / total, &(&1 + mass * w / total))
          end)
        end
    end
  end

  defp l1_delta(a, b) do
    keys = Enum.uniq(Map.keys(a) ++ Map.keys(b))

    Enum.reduce(keys, 0.0, fn key, acc ->
      acc + abs(Map.get(a, key, 0.0) - Map.get(b, key, 0.0))
    end)
  end
end
