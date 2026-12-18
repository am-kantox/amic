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

  ## Semantic layer

  When `:include_topics` is set (the default), `actor_topics` rows are projected
  onto `Graph.Actor.topics`, and actors sharing a topic gain a weighted
  `:semantic` edge. That is what lets the walk reach people with no social path
  to the seed.
  """

  import Ecto.Query

  alias AmicCore.Graph
  alias AmicStore.{Actor, ActorTopic, Follow, OptOutEntry, Repo}

  @default_max_topic_neighbours 200
  @default_max_topic_bucket 100

  @doc """
  Load the whole store as an `AmicCore.Graph`.

  For Phase 1 corpora this is fine. At larger scale this becomes a bounded
  neighbourhood load seeded at the requesting user; the signature stays the
  same.

  ## Options

    * `:include_topics` — project topic vectors and semantic edges (default `true`)
    * `:semantic_edge_min` — minimum cosine similarity for a semantic edge
      (default `0.5`)
  """
  @spec load(keyword()) :: Graph.t()
  def load(opts \\ []) do
    actors = Repo.all(Actor)
    follows = Repo.all(Follow)
    id_to_ap = Map.new(actors, fn a -> {a.id, a.ap_id} end)
    topics = load_topics(actors, opts)
    opted_out = opted_out_set(Enum.map(actors, & &1.ap_id))

    graph =
      Enum.reduce(actors, Graph.new(), fn actor, acc ->
        Graph.put_actor(acc, %Graph.Actor{
          id: actor.ap_id,
          host: actor.host,
          langs: actor.langs || [],
          topics: Map.get(topics, actor.id, %{}),
          content_summary: actor.content_summary,
          discoverable: actor.discoverable,
          opted_out: actor.opted_out or MapSet.member?(opted_out, actor.ap_id),
          active?: actor.active
        })
      end)

    graph
    |> add_follow_edges(follows, id_to_ap)
    |> add_semantic_edges(actors, topics, opts)
  end

  # The opt-out registry is authoritative: an actor whose row predates the
  # opt-out must still be excluded. Scoped to the loaded actor ids so a large
  # registry is never scanned in full on every neighbourhood load.
  defp opted_out_set([]), do: MapSet.new()

  defp opted_out_set(ap_ids) do
    MapSet.new(Repo.all(from(o in OptOutEntry, where: o.ap_id in ^ap_ids, select: o.ap_id)))
  end

  defp add_follow_edges(graph, follows, id_to_ap) do
    Enum.reduce(follows, graph, fn follow, acc ->
      case {Map.get(id_to_ap, follow.follower_id), Map.get(id_to_ap, follow.followee_id)} do
        {nil, _} -> acc
        {_, nil} -> acc
        {from, to} -> Graph.add_edge(acc, from, to, :social)
      end
    end)
  end

  # Actors sharing a topic get a weak semantic edge, so the walk can reach
  # people with no social path to the seed.
  defp add_semantic_edges(graph, _actors, _topics, include_topics: false), do: graph

  defp add_semantic_edges(graph, actors, topics, opts) do
    min_sim = Keyword.get(opts, :semantic_edge_min, 0.25)
    max_bucket = Keyword.get(opts, :max_topic_bucket, @default_max_topic_bucket)

    with_topics =
      actors
      |> Enum.map(fn a -> {a.ap_id, Map.get(topics, a.id, %{})} end)
      |> Enum.reject(fn {_ap, vec} -> map_size(vec) == 0 end)

    # Group by shared topic to avoid the O(n^2) all-pairs comparison, and cap
    # each topic bucket so a common topic cannot trigger O(k^2) memory blow-up.
    by_topic =
      Enum.reduce(with_topics, %{}, fn {ap_id, vec}, acc ->
        Enum.reduce(vec, acc, fn {topic, weight}, inner ->
          Map.update(inner, topic, [{weight, ap_id}], &[{weight, ap_id} | &1])
        end)
      end)

    pairs =
      by_topic
      |> Enum.flat_map(fn {_topic, weighted_ids} ->
        ids =
          weighted_ids
          |> Enum.sort_by(fn {w, id} -> {-w, id} end)
          |> Enum.take(max_bucket)
          |> Enum.map(fn {_w, id} -> id end)

        unordered_pairs(ids)
      end)
      |> Enum.uniq()

    vectors = Map.new(with_topics)

    Enum.reduce(pairs, graph, fn {a, b}, acc ->
      if AmicNlp.Topic.similarity(Map.fetch!(vectors, a), Map.fetch!(vectors, b)) >= min_sim do
        acc
        |> Graph.add_edge(a, b, :semantic)
        |> Graph.add_edge(b, a, :semantic)
      else
        acc
      end
    end)
  end

  defp unordered_pairs([]), do: []
  defp unordered_pairs([_]), do: []

  defp unordered_pairs([head | tail]) do
    Enum.map(tail, fn other -> {head, other} end) ++ unordered_pairs(tail)
  end

  defp load_topics(_actors, include_topics: false), do: %{}

  defp load_topics(actors, _opts) do
    ids = Enum.map(actors, & &1.id)

    Repo.all(from(t in ActorTopic, where: t.actor_id in ^ids))
    |> Enum.group_by(& &1.actor_id, fn t -> {t.topic, t.weight} end)
    |> Map.new(fn {actor_id, pairs} -> {actor_id, Map.new(pairs)} end)
  end

  @doc """
  Load the graph restricted to a bounded neighbourhood around `ap_id`.

  Walks out `depth` hops over follows in both directions, so the ranking can see
  co-follows (which need inbound edges) as well as subscriptions.

  Returns `{:ok, graph}` or `{:error, :not_found}`.

  ## Options

    * `:include_topics` — project topic vectors and semantic edges (default `true`)
    * `:semantic_edge_min` — minimum cosine similarity for a semantic edge
      (default `0.5`)
  """
  @spec load_neighbourhood(String.t(), non_neg_integer(), keyword()) ::
          {:ok, Graph.t()} | {:error, term()}
  def load_neighbourhood(ap_id, depth \\ 2, opts \\ []) do
    case Repo.get_by(Actor, ap_id: ap_id) do
      nil ->
        {:error, :not_found}

      actor ->
        # The seed is always included, even at depth 0.
        id_list =
          [actor.id]
          |> expand(depth, MapSet.new(), opts)
          |> MapSet.put(actor.id)
          |> MapSet.to_list()

        actors = Repo.all(from(a in Actor, where: a.id in ^id_list))

        follows =
          Repo.all(
            from(f in Follow,
              where: f.follower_id in ^id_list and f.followee_id in ^id_list
            )
          )

        topics = load_topics(actors, opts)
        {:ok, build(actors, follows, topics, opts)}
    end
  end

  # Breadth-first expansion over follows in both directions, plus shared topics.
  #
  # `depth` is the number of hops still permitted. Every call adds the current
  # frontier to `seen`; when no hops remain we stop, otherwise we discover the
  # next ring and recurse. This makes `load_neighbourhood(seed, 1)` return the
  # seed plus its direct neighbours.
  #
  # Semantic expansion matters: without it, an actor reachable only by shared
  # subject matter would never enter the graph, and the semantic layer would
  # have no effect on suggestions.
  defp expand(frontier, depth, seen, opts) do
    fresh = Enum.reject(frontier, &MapSet.member?(seen, &1))
    seen = Enum.reduce(fresh, seen, &MapSet.put(&2, &1))

    if depth <= 0 or fresh == [] do
      seen
    else
      next = follow_neighbours(fresh) ++ topic_neighbours(fresh, opts)
      expand(next, depth - 1, seen, opts)
    end
  end

  defp follow_neighbours(fresh) do
    Repo.all(
      from(f in Follow,
        where: f.follower_id in ^fresh or f.followee_id in ^fresh,
        select: {f.follower_id, f.followee_id}
      )
    )
    |> Enum.flat_map(fn {a, b} -> [a, b] end)
    |> Enum.uniq()
  end

  defp topic_neighbours(_fresh, include_topics: false), do: []

  defp topic_neighbours(fresh, opts) do
    max_neighbours = Keyword.get(opts, :max_topic_neighbours, @default_max_topic_neighbours)

    topics =
      Repo.all(
        from(t in ActorTopic,
          where: t.actor_id in ^fresh,
          select: t.topic,
          distinct: true
        )
      )

    if topics == [] do
      []
    else
      Repo.all(
        from(t in ActorTopic,
          where: t.topic in ^topics and t.actor_id not in ^fresh,
          group_by: t.actor_id,
          order_by: [desc: max(t.weight), asc: t.actor_id],
          limit: ^max_neighbours,
          select: t.actor_id
        )
      )
    end
  end

  defp build(actors, follows, topics, opts) do
    id_to_ap = Map.new(actors, fn a -> {a.id, a.ap_id} end)
    opted_out = opted_out_set(Enum.map(actors, & &1.ap_id))

    graph =
      Enum.reduce(actors, Graph.new(), fn actor, acc ->
        Graph.put_actor(acc, %Graph.Actor{
          id: actor.ap_id,
          host: actor.host,
          langs: actor.langs || [],
          topics: Map.get(topics, actor.id, %{}),
          content_summary: actor.content_summary,
          discoverable: actor.discoverable,
          opted_out: actor.opted_out or MapSet.member?(opted_out, actor.ap_id),
          active?: actor.active
        })
      end)

    graph
    |> then(fn g ->
      Enum.reduce(follows, g, fn follow, acc ->
        with from when not is_nil(from) <- Map.get(id_to_ap, follow.follower_id),
             to when not is_nil(to) <- Map.get(id_to_ap, follow.followee_id) do
          Graph.add_edge(acc, from, to, :social)
        else
          _ -> acc
        end
      end)
    end)
    |> add_semantic_edges(actors, topics, opts)
  end
end
