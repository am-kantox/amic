defmodule AmicCore.Score do
  @moduledoc """
  Stage-two feature re-ranking and explanation.

  The walk (`AmicCore.Rank.Walk`) provides recall cheaply. This module provides
  precision and, crucially, **explanations** — the walk gives us candidate
  actors, this gives us the reasons.

  ## Signals

  | Signal | Direction | Rationale |
  |---|---|---|
  | Mutual subscriptions (Jaccard) | high | strongest, cheapest signal |
  | Co-follow (both follow X) | high | "missing follow" |
  | Topic cosine similarity | medium | subject matter |
  | Interaction proximity | medium | real affinity |
  | Popularity | **negative** | dampen mega-accounts |

  Language overlap is a hard filter, applied in `AmicCore.Rank.Walk`, not here.
  """

  alias AmicCore.Graph

  @doc """
  Re-rank walk candidates with explicit features.

  Returns `[{actor_id, final_score, explanations}]` sorted by descending score,
  where `explanations` is a list of human-readable reason strings.

  ## Options

    * `:weights` — per-signal weights, overriding the defaults
    * `:limit` — max results (default `20`)
  """
  @spec rerank(Graph.t(), binary(), [{binary(), float()}], keyword()) ::
          [{binary(), float(), [String.t()]}]
  def rerank(%Graph{} = graph, seed, candidates, opts \\ []) do
    weights = Map.new(Keyword.merge(default_weights(), Keyword.get(opts, :weights, [])))
    limit = max(Keyword.get(opts, :limit, 20), 0)
    subjects = Keyword.get(opts, :subjects, [])
    instance_health = Keyword.get(opts, :instance_health, %{})

    seed_follows = MapSet.new(Graph.out_neighbours(graph, seed, :social))

    candidates
    |> Enum.map(fn {actor, walk_score} ->
      features = features(graph, seed, seed_follows, actor)
      health = instance_health(graph, actor, instance_health)
      subj = subject_match(graph, actor, subjects)

      combined =
        walk_score * Map.get(weights, :walk) +
          features.mutual * Map.get(weights, :mutual) +
          features.cofollow * Map.get(weights, :cofollow) +
          features.topic * Map.get(weights, :topic) +
          features.interaction * Map.get(weights, :interaction) +
          subj * Map.get(weights, :subject) +
          health * Map.get(weights, :health) -
          features.popularity * Map.get(weights, :popularity)

      {actor, combined, explain(graph, seed, actor, features, subj, subjects, health)}
    end)
    |> Enum.sort_by(fn {actor, score, _} -> {-score, actor} end)
    |> Enum.take(limit)
  end

  @doc "Default signal weights."
  @spec default_weights() :: keyword(float())
  def default_weights do
    [
      walk: 1.0,
      mutual: 0.8,
      cofollow: 0.6,
      topic: 0.4,
      interaction: 0.5,
      popularity: 0.3,
      subject: 0.5,
      health: 0.4
    ]
  end

  @doc """
  Instance health for an actor's host, in `0.0..1.0`.

  `instance_health` maps `host => score`, where `1.0` is a healthy instance and
  `0.0` is one that is down, defederated, or churning. An actor on an unknown
  host scores `0.5` — neutral, so an unmeasured instance neither gains nor loses.

  ## Why this is injected rather than computed

  Health is a fact about the network, not about the graph: it needs uptime
  probes and defederation tracking, which are I/O. `amic_core` stays pure, so the
  caller supplies the map and this function only interprets it.
  """
  @spec instance_health(Graph.t(), String.t(), %{String.t() => float()}) :: float()
  def instance_health(_graph, _actor, health) when map_size(health) == 0, do: 0.0

  def instance_health(%Graph{} = graph, actor, health) do
    case Map.get(graph.actors, actor) do
      nil ->
        0.0

      %Graph.Actor{host: host} ->
        case Map.get(health, host) do
          nil -> 0.5
          score when is_number(score) -> score |> max(0.0) |> min(1.0)
        end
    end
  end

  @doc """
  Fraction of the requested subjects this actor covers, in `0.0..1.0`.

  Returns `0.0` when no subjects are requested, so the signal drops out of the
  sum rather than biasing it.
  """
  @spec subject_match(AmicCore.Graph.t(), String.t(), [String.t()]) :: float()
  def subject_match(_graph, _actor, []), do: 0.0

  def subject_match(%Graph{} = graph, actor, subjects) do
    case Map.get(graph.actors, actor) do
      nil ->
        0.0

      %Graph.Actor{topics: topics} when map_size(topics) == 0 ->
        0.0

      %Graph.Actor{topics: topics} ->
        hits = Enum.count(subjects, &Map.has_key?(topics, &1))
        hits / length(subjects)
    end
  end

  @doc """
  Compute the raw feature values for one candidate.

  Exposed separately so callers can inspect features without ranking.
  """
  @spec features(Graph.t(), binary(), MapSet.t(), binary()) :: map()
  def features(%Graph{} = graph, seed, seed_follows, actor) do
    actor_follows = MapSet.new(Graph.out_neighbours(graph, actor, :social))
    actor_followers = MapSet.new(Graph.in_neighbours(graph, actor, :social))

    %{
      mutual: mutual(seed_follows, actor_follows),
      cofollow: cofollow(seed_follows, actor_followers, actor),
      topic: topic_similarity(graph, seed, actor),
      interaction: interaction_strength(graph, seed, actor),
      popularity: popularity(graph, actor)
    }
  end

  # Overlap between the two actors' subscription sets.
  #
  # This is Jaccard similarity over *follow sets*: two people who subscribe to
  # many of the same accounts get a high score. It is deliberately not
  # `Graph.mutual?/3` -- a reciprocal follow is a much rarer, stronger signal
  # handled by `cofollow/3` (which also sees the reverse direction).
  defp mutual(seed_follows, actor_follows) do
    jaccard(seed_follows, actor_follows)
  end

  defp jaccard(a, b) do
    union = MapSet.size(MapSet.union(a, b))

    if union == 0 do
      0.0
    else
      MapSet.size(MapSet.intersection(a, b)) / union
    end
  end

  # "They follow someone you follow, and you don't follow them yet."
  defp cofollow(seed_follows, actor_followers, actor) do
    if MapSet.member?(seed_follows, actor) do
      0.0
    else
      shared = MapSet.size(MapSet.intersection(seed_follows, actor_followers))
      if shared > 0, do: shared / max(MapSet.size(seed_follows), 1), else: 0.0
    end
  end

  defp topic_similarity(graph, seed, actor) do
    with %Graph.Actor{topics: a} <- Map.get(graph.actors, seed),
         %Graph.Actor{topics: b} <- Map.get(graph.actors, actor) do
      cosine(a, b)
    else
      _ -> 0.0
    end
  end

  defp cosine(a, b) do
    dot = Enum.reduce(a, 0.0, fn {t, w}, acc -> acc + w * Map.get(b, t, 0.0) end)
    na = :math.sqrt(Enum.reduce(a, 0.0, fn {_t, w}, acc -> acc + w * w end))
    nb = :math.sqrt(Enum.reduce(b, 0.0, fn {_t, w}, acc -> acc + w * w end))

    if na == 0.0 or nb == 0.0, do: 0.0, else: dot / (na * nb)
  end

  defp interaction_strength(graph, seed, actor) do
    forward = Map.get(graph.edges, {seed, actor})
    backward = Map.get(graph.edges, {actor, seed})

    [forward, backward]
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(0.0, fn edge, acc -> acc + Map.get(edge.layers, :interaction, 0.0) end)
    |> min(1.0)
  end

  defp popularity(graph, actor) do
    followers = length(Graph.in_neighbours(graph, actor, :social))
    total = max(Graph.size(graph) - 1, 1)
    followers / total
  end

  defp explain(graph, seed, actor, features, subj_score, subjects, health) do
    reasons =
      [
        {features.mutual, fn -> "shares subscriptions with you" end},
        {features.cofollow, fn -> "followed by people you follow" end},
        {features.topic, fn -> topic_reason(graph, seed, actor) end},
        {subj_score, fn -> subject_reason(graph, actor, subjects) end},
        {features.interaction, fn -> "you have interacted before" end}
      ]
      |> Enum.filter(fn {score, _} -> score > 0.0 end)
      |> Enum.sort_by(fn {score, _} -> -score end)
      |> Enum.map(fn {_score, fun} -> fun.() end)
      |> Enum.uniq()

    # FEP-7e9f requires a non-empty reason list. A candidate reached only by the
    # walk (a friend-of-a-friend with no other signal) still deserves an honest
    # explanation rather than an empty list.
    reasons =
      case reasons do
        [] -> ["connected through people you follow"]
        _ -> reasons
      end

    # Only mention health when it is a real signal: an unmeasured instance
    # scores 0.0 (health disabled) or 0.5 (neutral), neither of which is worth
    # telling the user about.
    cond do
      health >= 0.75 -> reasons ++ ["their instance is reliable"]
      health > 0.0 and health < 0.25 -> reasons ++ ["their instance has been unreliable"]
      true -> reasons
    end
  end

  defp topic_reason(graph, seed, actor) do
    with %Graph.Actor{topics: seed_topics} when map_size(seed_topics) > 0 <-
           Map.get(graph.actors, seed),
         %Graph.Actor{topics: actor_topics} when map_size(actor_topics) > 0 <-
           Map.get(graph.actors, actor) do
      shared =
        seed_topics
        |> Map.keys()
        |> Enum.filter(&Map.has_key?(actor_topics, &1))
        |> Enum.sort_by(fn t ->
          {-(Map.get(seed_topics, t, 0.0) * Map.get(actor_topics, t, 0.0)), t}
        end)
        |> Enum.take(4)

      case shared do
        [] -> "similar subject matter"
        topics -> "posts about " <> Enum.join(topics, ", ")
      end
    else
      _ ->
        "similar subject matter"
    end
  end

  defp subject_reason(graph, actor, subjects) do
    case Map.get(graph.actors, actor) do
      %Graph.Actor{topics: actor_topics} when map_size(actor_topics) > 0 ->
        matched =
          subjects
          |> Enum.filter(&Map.has_key?(actor_topics, &1))
          |> Enum.sort()

        case matched do
          [] -> "matches your requested subjects"
          list -> "posts about " <> Enum.join(list, ", ")
        end

      _ ->
        "matches your requested subjects"
    end
  end
end
