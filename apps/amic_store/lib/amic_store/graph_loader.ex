defmodule AmicStore.GraphLoader do
  @moduledoc """
  Bridges the persisted store to the pure `AmicCore.Graph`.

  This is the seam that keeps `amic_core` free of Ecto: the loader reads rows,
  projects them into plain structs, and hands the result to the ranking engine.
  `amic_core` never learns that Postgres exists.

  ## Opt-out

  Opted-out actors are loaded with `opted_out: true` rather than filtered out
  here. `AmicCore.Graph.suggestable?/2` then excludes them at query time, so a
  single source of truth governs exclusion.
  """

  import Ecto.Query

  alias AmicCore.Graph
  alias AmicStore.{Actor, Follow, Repo}

  @doc """
  Load the whole store as an `AmicCore.Graph`.

  For Phase 1 corpora this is fine. At larger scale this becomes a bounded
  neighbourhood load seeded at the requesting user; the signature stays the
  same.
  """
  @spec load() :: Graph.t()
  def load do
    actors = Repo.all(Actor)
    follows = Repo.all(Follow)
    id_to_ap = Map.new(actors, fn a -> {a.id, a.ap_id} end)

    graph =
      Enum.reduce(actors, Graph.new(), fn actor, acc ->
        Graph.put_actor(acc, %Graph.Actor{
          id: actor.ap_id,
          host: actor.host,
          langs: actor.langs || [],
          discoverable: actor.discoverable,
          opted_out: actor.opted_out,
          active?: actor.active
        })
      end)

    Enum.reduce(follows, graph, fn follow, acc ->
      case {Map.get(id_to_ap, follow.follower_id), Map.get(id_to_ap, follow.followee_id)} do
        {nil, _} -> acc
        {_, nil} -> acc
        {from, to} -> Graph.add_edge(acc, from, to, :social)
      end
    end)
  end

  @doc """
  Load the graph restricted to a bounded neighbourhood around `ap_id`.

  Walks out `depth` hops over follows in both directions, so the ranking can see
  co-follows (which need inbound edges) as well as subscriptions.

  Returns `{:ok, graph}` or `{:error, :not_found}`.
  """
  @spec load_neighbourhood(String.t(), pos_integer()) :: {:ok, Graph.t()} | {:error, term()}
  def load_neighbourhood(ap_id, depth \\ 2) do
    case Repo.get_by(Actor, ap_id: ap_id) do
      nil ->
        {:error, :not_found}

      actor ->
        # The seed is always included, even at depth 0.
        ids = MapSet.put(expand([actor.id], depth, MapSet.new()), actor.id)

        actors =
          Repo.all(from(a in Actor, where: a.id in ^MapSet.to_list(ids)))

        follows =
          Repo.all(
            from(f in Follow,
              where:
                f.follower_id in ^MapSet.to_list(ids) or f.followee_id in ^MapSet.to_list(ids)
            )
          )

        {:ok, build(actors, follows)}
    end
  end

  # Breadth-first expansion over follows in both directions.
  #
  # `depth` is the number of hops still permitted. Every call adds the current
  # frontier to `seen`; when no hops remain we stop, otherwise we discover the
  # next ring and recurse. This makes `load_neighbourhood(seed, 1)` return the
  # seed plus its direct neighbours.
  defp expand(frontier, depth, seen) do
    fresh = Enum.reject(frontier, &MapSet.member?(seen, &1))
    seen = Enum.reduce(fresh, seen, &MapSet.put(&2, &1))

    if depth <= 0 or fresh == [] do
      seen
    else
      next =
        Repo.all(
          from(f in Follow,
            where: f.follower_id in ^fresh or f.followee_id in ^fresh,
            select: {f.follower_id, f.followee_id}
          )
        )
        |> Enum.flat_map(fn {a, b} -> [a, b] end)
        |> Enum.uniq()

      expand(next, depth - 1, seen)
    end
  end

  defp build(actors, follows) do
    id_to_ap = Map.new(actors, fn a -> {a.id, a.ap_id} end)

    graph =
      Enum.reduce(actors, Graph.new(), fn actor, acc ->
        Graph.put_actor(acc, %Graph.Actor{
          id: actor.ap_id,
          host: actor.host,
          langs: actor.langs || [],
          discoverable: actor.discoverable,
          opted_out: actor.opted_out,
          active?: actor.active
        })
      end)

    Enum.reduce(follows, graph, fn follow, acc ->
      with from when not is_nil(from) <- Map.get(id_to_ap, follow.follower_id),
           to when not is_nil(to) <- Map.get(id_to_ap, follow.followee_id) do
        Graph.add_edge(acc, from, to, :social)
      else
        _ -> acc
      end
    end)
  end
end
