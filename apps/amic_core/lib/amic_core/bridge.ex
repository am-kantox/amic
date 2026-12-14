defmodule AmicCore.Bridge do
  @moduledoc """
  Echo-chamber-breaking suggestions: accounts that connect otherwise separate
  parts of the network.

  Ordinary recommendation optimises for similarity — more of what you already
  follow. That is useful, and it is also how a feed becomes a bubble. A bridge is
  the opposite: someone who spans communities you are not in, and whose value is
  precisely that they are *not* like your current follows.

  ## The signal

  A candidate is a bridge when it has **high betweenness centrality** and **low
  overlap** with the seed's existing subscriptions. Both halves matter:

    * high betweenness alone surfaces popular hubs, which are not interesting;
    * low overlap alone surfaces strangers, which is noise.

  Together they surface the accounts that sit between clusters.

  ## Why this is not part of the normal ranking

  `AmicCore.Score` deliberately rewards similarity. Bridges are the inverse
  objective, so they are a separate mode rather than another weight in the same
  sum — mixing them would make both signals weaker.

  ## Determinism

  Betweenness is sampled with a fixed stride, not randomly, so the same graph
  always produces the same bridges.
  """

  alias AmicCore.Graph
  alias AmicCore.Graph.Betweenness

  @default_limit 10
  @default_samples 100

  @doc """
  Find bridge candidates for `seed`.

  Returns `[{actor_id, score, reasons}]` sorted by descending score, in the same
  shape as `AmicCore.Score.rerank/4` so the two can be rendered identically.

  ## Options

    * `:limit` — max results (default `#{@default_limit}`)
    * `:samples` — betweenness source samples (default `#{@default_samples}`)
    * `:max_overlap` — reject candidates sharing more than this fraction of the
      seed's subscriptions (default `0.5`)
    * `:langs` — hard language filter, as elsewhere
  """
  @spec suggest(Graph.t(), String.t(), keyword()) :: [{String.t(), float(), [String.t()]}]
  def suggest(%Graph{} = graph, seed, opts \\ []) do
    limit = max(Keyword.get(opts, :limit, @default_limit), 0)
    samples = Keyword.get(opts, :samples, @default_samples)
    max_overlap = Keyword.get(opts, :max_overlap, 0.5)
    langs = Keyword.get(opts, :langs, [])

    seed_follows = MapSet.new(Graph.out_neighbours(graph, seed, :social))

    graph
    |> Betweenness.scores(samples)
    |> Enum.map(fn {actor, centrality} ->
      {actor, centrality, overlap(graph, seed_follows, actor)}
    end)
    |> Enum.reject(fn {actor, _c, _o} -> actor == seed or MapSet.member?(seed_follows, actor) end)
    |> Enum.filter(fn {actor, _c, _o} -> Graph.suggestable?(graph, actor) end)
    |> Enum.filter(fn {actor, _c, _o} -> lang_match?(graph, actor, langs) end)
    |> Enum.reject(fn {_actor, _c, overlap} -> overlap > max_overlap end)
    |> Enum.map(fn {actor, centrality, overlap} ->
      score = centrality * (1.0 - overlap)
      {actor, score, explain(centrality, overlap, graph, actor)}
    end)
    |> Enum.sort_by(fn {actor, score, _} -> {-score, actor} end)
    |> Enum.take(limit)
  end

  @doc """
  Fraction of `actor`'s subscriptions that the seed also follows, in `0.0..1.0`.

  Returns `0.0` for an actor with no subscriptions: a stranger is maximally
  dissimilar, which is the point of a bridge.
  """
  @spec overlap(Graph.t(), MapSet.t(), String.t()) :: float()
  def overlap(%Graph{} = graph, seed_follows, actor) do
    actor_follows = MapSet.new(Graph.out_neighbours(graph, actor, :social))

    if MapSet.size(actor_follows) == 0 do
      0.0
    else
      MapSet.size(MapSet.intersection(seed_follows, actor_follows)) /
        MapSet.size(actor_follows)
    end
  end

  defp lang_match?(_graph, _actor, []), do: true

  defp lang_match?(graph, actor, langs) do
    case Map.get(graph.actors, actor) do
      nil -> false
      %Graph.Actor{langs: actor_langs} -> Enum.any?(actor_langs, &(&1 in langs))
    end
  end

  defp explain(centrality, overlap, graph, actor) do
    base =
      if centrality > 0.5 do
        ["connects otherwise separate parts of the network"]
      else
        ["spans communities you are not in"]
      end

    base =
      if overlap < 0.2 do
        base ++ ["you share almost no subscriptions with them"]
      else
        base
      end

    case Map.get(graph.actors, actor) do
      %Graph.Actor{topics: topics} when map_size(topics) > 0 ->
        base ++ ["posts about " <> (topics |> Map.keys() |> Enum.sort() |> Enum.join(", "))]

      _ ->
        base
    end
  end

  @doc """
  Score a candidate the way `suggest/3` does, for callers that already hold a
  centrality map.

  Exposed so a caller can compute betweenness once and score many seeds.
  """
  @spec score(Graph.t(), String.t(), %{String.t() => float()}, keyword()) ::
          [{String.t(), float()}]
  def score(%Graph{} = graph, seed, centrality, opts \\ []) do
    max_overlap = Keyword.get(opts, :max_overlap, 0.5)
    seed_follows = MapSet.new(Graph.out_neighbours(graph, seed, :social))

    centrality
    |> Enum.reject(fn {actor, _} -> actor == seed or MapSet.member?(seed_follows, actor) end)
    |> Enum.filter(fn {actor, _} -> Graph.suggestable?(graph, actor) end)
    |> Enum.map(fn {actor, c} -> {actor, c, overlap(graph, seed_follows, actor)} end)
    |> Enum.reject(fn {_actor, _c, o} -> o > max_overlap end)
    |> Enum.map(fn {actor, c, o} -> {actor, c * (1.0 - o)} end)
    |> Enum.sort_by(fn {actor, s} -> {-s, actor} end)
  end
end
