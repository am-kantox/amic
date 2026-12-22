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
        "suggestions" => [%{"actor", "confidence", "reasons", "summary"}]
      }

  `summary` is a one-line description of the suggested author's content — the
  same text the graph's hover card shows. A handle alone does not tell you
  whether you want to follow someone.

  Deliberately flat: a renderer should not have to walk a nested structure, and
  a flat list is what graph libraries expect.
  """

  import Ecto.Query

  alias AmicApi.AutoCrawl
  alias AmicCore.{Graph, Reciprocity, Score, Suggestion}
  alias AmicCore.Rank.Walk
  alias AmicStore.{Actor, OptOutEntry, Repo}

  @default_depth 2
  @max_fallback_depth 3
  @default_limit 20
  @max_first_circle_crawl 20
  @max_profile_backfill_per_graph 30
  @profile_attempt_cooldown_seconds 86_400

  @doc """
  Build the payload for `ap_id`.

  When the initial depth-2 / language-filtered walk yields no suggestions,
  gracefully looks deeper before giving up:

    1. Widens the neighbourhood to depth 3 (when `depth < 3`).
    2. Relaxes the hard language filter if crawled actors lack language metadata.
    3. Falls back to reciprocal followers or top-connected suggestable actors
       in the neighbourhood (still strictly respecting opt-out and discoverability).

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
        safe_mark_crawl_root(ap_id)

        {graph, sug, note} =
          resolve_suggestions_with_fallback(graph, ap_id, depth, limit, langs, opts)

        payload = render(graph, ap_id, sug, note, now)
        maybe_enqueue_unprofiled_nodes(payload["nodes"], opts)

        if sug != [] do
          maybe_enqueue_uncrawled_first_circle(graph, ap_id, opts)
        end

        {:ok, payload}
    end
  end

  defp safe_mark_crawl_root(ap_id) do
    _ = AmicCrawl.Store.Ecto.set_crawl_circle(ap_id, 0)
    :ok
  rescue
    _ -> :ok
  end

  defp maybe_enqueue_unprofiled_nodes(nodes, opts) do
    enqueuer =
      case Keyword.get(opts, :profile_enqueue) do
        fun when is_function(fun, 1) ->
          fn node -> fun.(node["id"]) end

        nil ->
          if AutoCrawl.enabled?() do
            fn node ->
              priority = if node["followed"], do: 1, else: 2
              Oban.insert(AmicCrawl.Worker.ProfileActor.new_job(node["id"], priority: priority))
            end
          else
            nil
          end
      end

    if enqueuer do
      candidates = Enum.filter(nodes, &needs_profile?/1)
      recently_attempted = recently_attempted_profile_ids(Enum.map(candidates, & &1["id"]))

      candidates
      |> Enum.reject(&MapSet.member?(recently_attempted, &1["id"]))
      |> Enum.take(@max_profile_backfill_per_graph)
      |> Enum.each(&safe_enqueue(enqueuer, &1))
    end

    :ok
  end

  defp recently_attempted_profile_ids([]), do: MapSet.new()

  defp recently_attempted_profile_ids(ap_ids) do
    cutoff =
      DateTime.utc_now()
      |> DateTime.add(-@profile_attempt_cooldown_seconds, :second)
      |> DateTime.truncate(:second)

    MapSet.new(
      Repo.all(
        from(a in Actor,
          where: a.ap_id in ^ap_ids and a.profile_attempted_at >= ^cutoff,
          select: a.ap_id
        )
      )
    )
  rescue
    _ -> MapSet.new()
  end

  defp safe_enqueue(enqueuer, id) do
    enqueuer.(id)
  rescue
    _ -> :ok
  end

  # An account that appears on a graph is queued for profiling when it has no
  # topics yet, or when it has no summary younger than the cache TTL. The
  # summary check is what keeps a graph from re-summarising the same account
  # on every request: within the TTL the node is left alone.
  defp needs_profile?(%{"seed" => true}), do: false

  defp needs_profile?(node) do
    topics = node["topics"] || []

    topics == [] or not AmicCrawl.ContentSummary.summary_fresh?(node["id"])
  rescue
    _ -> false
  end

  defp resolve_suggestions_with_fallback(graph, ap_id, depth, limit, langs, opts) do
    case suggestions(graph, ap_id, limit, langs) do
      [_ | _] = found ->
        {graph, found, nil}

      [] ->
        # 1. Look deeper (depth 3) if we haven't already.
        {wider_graph, widened?} =
          if depth < @max_fallback_depth do
            case AmicStore.GraphLoader.load_neighbourhood(ap_id, @max_fallback_depth) do
              {:ok, deeper} -> {deeper, true}
              _ -> {graph, false}
            end
          else
            {graph, false}
          end

        case if(widened?, do: suggestions(wider_graph, ap_id, limit, langs), else: []) do
          [_ | _] = found ->
            {wider_graph, found,
             "Looked deeper (3 hops) to find suggestions in your extended neighbourhood."}

          [] ->
            fallback_without_lang_or_walk(wider_graph, ap_id, limit, langs, opts)
        end
    end
  end

  defp fallback_without_lang_or_walk(graph, ap_id, limit, langs, opts) do
    # 2. If a language filter was supplied and crawled actors have no matching
    #    language tags yet, relax the language filter so we still return real
    #    structural suggestions.
    lang_relaxed =
      if langs != [] do
        suggestions(graph, ap_id, limit, [])
      else
        []
      end

    case lang_relaxed do
      [_ | _] = found ->
        lang_list = Enum.join(langs, ", ")

        {graph, found,
         "No actors in this neighbourhood had language metadata matching #{lang_list} yet — showing best structural suggestions instead."}

      [] ->
        # 3. Try reciprocal followers, then top-connected suggestable actors in
        #    the loaded neighbourhood.
        case reciprocal_fallback(graph, ap_id, limit) do
          [_ | _] = found ->
            {graph, found, "Showing accounts that already follow you."}

          [] ->
            case neighbourhood_fallback(graph, ap_id, limit) do
              [_ | _] = found ->
                {graph, found, nil}

              [] ->
                queued = enqueue_first_circle(graph, ap_id, opts)

                note =
                  if queued > 0 do
                    "The neighbourhood is too small, but we started to crawl the first circle."
                  else
                    nil
                  end

                {graph, [], note}
            end
        end
    end
  end

  defp enqueue_first_circle(graph, ap_id, opts) do
    enqueuer = first_circle_enqueuer(opts)

    targets =
      graph
      |> first_circle_targets(ap_id)
      |> Enum.take(@max_first_circle_crawl)

    targets = if targets == [], do: [ap_id], else: targets

    Enum.count(targets, fn url ->
      match?({:queued, _}, enqueuer.(url))
    end)
  end

  defp maybe_enqueue_uncrawled_first_circle(graph, ap_id, opts) do
    targets = first_circle_targets(graph, ap_id)

    if targets != [] do
      enqueuer = first_circle_enqueuer(opts)

      targets
      |> uncrawled_ap_ids()
      |> Enum.take(@max_first_circle_crawl)
      |> Enum.each(&safe_enqueue(enqueuer, &1))
    end

    :ok
  end

  defp first_circle_enqueuer(opts) do
    Keyword.get(opts, :enqueue, fn url ->
      AutoCrawl.maybe_enqueue(url, max_depth: 1, max_actors: 40, priority: 1)
    end)
  end

  defp first_circle_targets(graph, ap_id) do
    case Graph.out_neighbours(graph, ap_id, :social) do
      [_ | _] = out -> out
      [] -> Graph.in_neighbours(graph, ap_id, :social)
    end
    |> Enum.reject(&(&1 == ap_id))
    |> Enum.uniq()
  end

  defp uncrawled_ap_ids(ap_ids) do
    Repo.all(
      from(a in Actor,
        left_join: o in OptOutEntry,
        on: o.ap_id == a.ap_id,
        where:
          a.ap_id in ^ap_ids and
            is_nil(a.follows_crawled_at) and
            a.discoverable == true and
            a.opted_out == false and
            a.active == true and
            is_nil(o.ap_id),
        select: a.ap_id
      )
    )
  rescue
    _ -> []
  end

  defp reciprocal_fallback(graph, ap_id, limit) do
    graph
    |> Reciprocity.suggest(ap_id, limit: limit)
    |> Enum.map(fn {actor, conf, reasons} ->
      %{
        "actor" => actor,
        "confidence" => Float.round(conf * 1.0, 4),
        "reasons" => reasons,
        "summary" => summarise(graph, actor)
      }
    end)
  end

  defp neighbourhood_fallback(graph, ap_id, limit) do
    followed = MapSet.new([ap_id | Graph.out_neighbours(graph, ap_id, :social)])

    in_degrees =
      Enum.reduce(graph.edges, %{}, fn {{_from, to}, _edge}, acc ->
        Map.update(acc, to, 1, &(&1 + 1))
      end)

    candidates =
      graph.actors
      |> Map.keys()
      |> Enum.reject(&MapSet.member?(followed, &1))
      |> Enum.filter(&Graph.suggestable?(graph, &1))
      |> Enum.sort_by(fn id -> {-Map.get(in_degrees, id, 0), id} end)
      |> Enum.take(limit)

    max_deg =
      candidates
      |> Enum.map(&Map.get(in_degrees, &1, 1))
      |> Enum.max(fn -> 1 end)
      |> max(1)

    Enum.map(candidates, fn id ->
      deg = Map.get(in_degrees, id, 1)

      %{
        "actor" => id,
        "confidence" => Float.round(deg / max_deg, 4),
        "reasons" => ["active in your extended neighbourhood"],
        "summary" => summarise(graph, id)
      }
    end)
  end

  defp render(graph, ap_id, sug, note, now) do
    visible = visible_actors(graph, ap_id)

    payload = %{
      "personOfInterest" => ap_id,
      "generatedAt" => DateTime.to_iso8601(now),
      "nodes" => nodes(graph, visible, ap_id, sug),
      "edges" => edges(graph, visible),
      "suggestions" => sug
    }

    if note, do: Map.put(payload, "note", note), else: payload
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

  defp nodes(graph, visible, ap_id, sug) do
    followed = MapSet.new(Graph.out_neighbours(graph, ap_id, :social))
    quality_map = quality_scores(graph, ap_id, sug)

    {seeds, others} =
      graph.actors
      |> Enum.filter(fn {id, _} -> MapSet.member?(visible, id) end)
      |> Enum.split_with(fn {id, _} -> id == ap_id end)

    sorted_others =
      Enum.sort_by(others, fn {id, _} -> {-Map.get(quality_map, id, 0.0), id} end)

    total_others = length(sorted_others)
    top10_cut = if total_others > 0, do: max(1, ceil(total_others * 0.10)), else: 0
    top30_cut = if total_others > 0, do: max(top10_cut, ceil(total_others * 0.30)), else: 0

    seed_nodes =
      Enum.map(seeds, fn {id, actor} ->
        build_node(id, actor, ap_id, followed, 1.0, "seed")
      end)

    other_nodes =
      sorted_others
      |> Enum.with_index()
      |> Enum.map(fn {{id, actor}, idx} ->
        cluster =
          cond do
            idx < top10_cut -> "top_10"
            idx < top30_cut -> "next_20"
            true -> "others"
          end

        quality = Map.get(quality_map, id, 0.0)
        build_node(id, actor, ap_id, followed, quality, cluster)
      end)

    seed_nodes ++ other_nodes
  end

  defp build_node(id, actor, ap_id, followed, quality, cluster) do
    top_topics = sorted_topics(actor)

    %{
      "id" => id,
      "name" => Path.basename(actor.id),
      "host" => actor.host,
      "langs" => actor.langs,
      "topics" => top_topics,
      "inclination" =>
        describe_inclination(actor.content_summary, top_topics, actor.langs, actor.host),
      "seed" => id == ap_id,
      "followed" => MapSet.member?(followed, id),
      "quality" => Float.round(quality * 1.0, 4),
      "cluster" => cluster
    }
  end

  # Curated topics first, then hashtags, then everything else by weight — so a
  # node's eight visible tags are the ones a human would have picked.
  defp sorted_topics(actor) do
    curated = MapSet.new(AmicNlp.Topic.topics())

    actor.topics
    |> Enum.filter(fn {topic, _weight} -> AmicNlp.Content.clean_term?(topic) end)
    |> Enum.sort_by(fn {topic, weight} ->
      tier =
        if MapSet.member?(curated, topic) or String.starts_with?(topic, "#"),
          do: 0,
          else: 1

      {tier, -weight, topic}
    end)
    |> Enum.map(fn {topic, _weight} -> topic end)
    |> Enum.take(8)
  end

  defp describe_inclination(<<_::utf8, _::binary>> = summary, _topics, _langs, _host) do
    summary
  end

  defp describe_inclination(_summary, [first], _langs, _host) do
    "Inclines towards #{first}"
  end

  defp describe_inclination(_summary, [first, second], _langs, _host) do
    "Inclines towards #{first} and #{second}"
  end

  defp describe_inclination(_summary, [first, second, third | _], _langs, _host) do
    "Inclines towards #{first}, #{second}, and #{third}"
  end

  defp describe_inclination(_summary, [], [_ | _] = langs, _host) do
    "Posts in #{Enum.join(Enum.take(langs, 3), ", ")} (topics not profiled yet)"
  end

  defp describe_inclination(_summary, [], [], <<_::utf8, _::binary>> = host) do
    "Active on #{host} (content not profiled yet)"
  end

  defp describe_inclination(_summary, [], [], _host) do
    "Content not profiled yet"
  end

  defp quality_scores(graph, ap_id, sug) do
    walk_scores =
      case Walk.rank(graph, ap_id, limit: 500, exclude_followed: false) do
        {:ok, candidates} ->
          graph
          |> Score.rerank(ap_id, candidates, limit: 500)
          |> Map.new(fn {actor, score, _reasons} -> {actor, max(score * 1.0, 0.0)} end)

        {:error, _} ->
          %{}
      end

    sug_scores =
      Map.new(sug, fn item ->
        {item["actor"], max((item["confidence"] || 0.0) * 1.0, 0.0)}
      end)

    raw = Map.merge(walk_scores, sug_scores, fn _k, v1, v2 -> max(v1, v2) end)
    max_score = raw |> Map.values() |> Enum.max(fn -> 0.0 end)

    if max_score > 0.0 do
      Map.new(raw, fn {k, v} -> {k, v / max_score} end)
    else
      raw
    end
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
            "reasons" => item.reasons,
            "summary" => summarise(graph, item.actor)
          }
        end)
    end
  end

  # A suggestion card is a person, and a handle alone does not tell you whether
  # you want to follow them. The summary is the same text the graph's hover card
  # shows: the actor's stored content summary when one exists, otherwise the
  # best description derivable from their topics, languages, or host.
  defp summarise(graph, actor_id) do
    case Map.get(graph.actors, actor_id) do
      nil ->
        nil

      actor ->
        topics = sorted_topics(actor)
        describe_inclination(actor.content_summary, topics, actor.langs, actor.host)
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

    {graph, sug, note} =
      case suggestions(graph, ap_id, limit, langs) do
        [_ | _] = found -> {graph, found, nil}
        [] -> fallback_without_lang_or_walk(graph, ap_id, limit, langs, opts)
      end

    render(graph, ap_id, sug, note, now)
  end
end
