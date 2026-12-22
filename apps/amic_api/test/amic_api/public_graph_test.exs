defmodule AmicApi.PublicGraphTest do
  use AmicStore.DataCase, async: false

  alias AmicApi.PublicGraph
  alias AmicStore.{Actor, Follow, Repo}

  defp insert_actor(ap_id, opts \\ []) do
    host = URI.parse(ap_id).host || "example.org"

    {:ok, actor} =
      Repo.insert(
        Actor.changeset(%Actor{}, %{
          ap_id: ap_id,
          host: host,
          langs: Keyword.get(opts, :langs, []),
          content_summary: Keyword.get(opts, :content_summary),
          discoverable: Keyword.get(opts, :discoverable, true),
          opted_out: Keyword.get(opts, :opted_out, false)
        })
      )

    actor
  end

  defp follow(a, b) do
    {:ok, _} = Repo.insert(Follow.changeset(%Follow{}, %{follower_id: a.id, followee_id: b.id}))
  end

  test "relaxes hard language filter when neighbourhood actors have no language metadata" do
    seed = insert_actor("https://a.example/users/seed", langs: [])
    friend = insert_actor("https://a.example/users/friend", langs: [])
    fof = insert_actor("https://b.example/users/fof", langs: [])

    follow(seed, friend)
    follow(friend, fof)

    {:ok, payload} = PublicGraph.build(seed.ap_id, langs: ["ru", "en", "es"], limit: 10)

    assert Enum.any?(payload["suggestions"], &(&1["actor"] == fof.ap_id))
    assert payload["note"] =~ "ru, en, es"
  end

  test "looks deeper to depth 3 when depth 2 has no suggestable candidates" do
    seed = insert_actor("https://a.example/users/seed")
    hop1 = insert_actor("https://a.example/users/hop1")
    hop2 = insert_actor("https://a.example/users/hop2", discoverable: false)
    hop3 = insert_actor("https://b.example/users/hop3")

    follow(seed, hop1)
    follow(hop1, hop2)
    follow(hop2, hop3)

    {:ok, payload} = PublicGraph.build(seed.ap_id, depth: 2, limit: 10)

    assert Enum.any?(payload["suggestions"], &(&1["actor"] == hop3.ap_id))
    assert payload["note"] =~ "3 hops"
  end

  test "falls back to reciprocal followers when seed follows nobody" do
    seed = insert_actor("https://a.example/users/seed")
    fan = insert_actor("https://b.example/users/fan")
    opted_out = insert_actor("https://b.example/users/out", opted_out: true)

    follow(fan, seed)
    follow(opted_out, seed)

    {:ok, payload} = PublicGraph.build(seed.ap_id, limit: 10)

    actors = Enum.map(payload["suggestions"], & &1["actor"])
    assert fan.ap_id in actors
    refute opted_out.ap_id in actors
  end

  test "queues first-circle direct neighbours and sets note when no suggestions exist" do
    seed = insert_actor("https://a.example/users/seed")
    friend1 = insert_actor("https://b.example/users/friend1")
    friend2 = insert_actor("https://c.example/users/friend2")

    follow(seed, friend1)
    follow(seed, friend2)

    parent = self()

    enqueuer = fn url ->
      send(parent, {:queued_neighbor, url})
      {:queued, url}
    end

    {:ok, payload} = PublicGraph.build(seed.ap_id, limit: 10, enqueue: enqueuer)

    assert payload["suggestions"] == []

    assert payload["note"] ==
             "The neighbourhood is too small, but we started to crawl the first circle."

    assert_received {:queued_neighbor, "https://b.example/users/friend1"}
    assert_received {:queued_neighbor, "https://c.example/users/friend2"}

    # Direct neighbours are marked as followed in the nodes payload.
    by_id = Map.new(payload["nodes"], &{&1["id"], &1})
    assert by_id[friend1.ap_id]["followed"] == true
    assert by_id[friend2.ap_id]["followed"] == true
    assert by_id[seed.ap_id]["followed"] == false
  end

  test "sorts neighbourhood actors by suggestion quality and assigns top_10, next_20, and others clusters" do
    seed = insert_actor("https://a.example/users/seed")
    friends = for i <- 1..3, do: insert_actor("https://a.example/users/friend#{i}")

    # Create 10 second-hop actors with varying incoming endorsements from friends
    # (named in reverse order so alphabetical != quality order).
    candidates =
      for i <- 1..10 do
        insert_actor("https://b.example/users/z_cand_#{String.pad_leading(to_string(i), 2, "0")}")
      end

    Enum.each(friends, &follow(seed, &1))

    # Candidate 10 gets followed by all 3 friends (highest quality);
    # Candidate 9 gets 2 friends; rest get 1 friend.
    best = List.last(candidates)
    second_best = Enum.at(candidates, 8)
    Enum.each(friends, &follow(&1, best))
    Enum.each(Enum.take(friends, 2), &follow(&1, second_best))
    Enum.each(Enum.take(candidates, 8), &follow(hd(friends), &1))

    {:ok, payload} = PublicGraph.build(seed.ap_id, limit: 10)

    non_seed = Enum.reject(payload["nodes"], & &1["seed"])
    qualities = Enum.map(non_seed, & &1["quality"])

    # Strictly sorted descending by quality.
    assert qualities == Enum.sort(qualities, :desc)

    # Clusters cover top_10, next_20, and others.
    clusters = non_seed |> Enum.map(& &1["cluster"]) |> Enum.uniq()
    assert "top_10" in clusters
    assert "next_20" in clusters
    assert "others" in clusters

    # Top 10% cluster has ~10% of non-seed actors and includes the best candidate.
    top10 = Enum.filter(non_seed, &(&1["cluster"] == "top_10"))
    next20 = Enum.filter(non_seed, &(&1["cluster"] == "next_20"))
    others = Enum.filter(non_seed, &(&1["cluster"] == "others"))

    assert length(top10) == ceil(length(non_seed) * 0.10)
    assert length(top10) + length(next20) == ceil(length(non_seed) * 0.30)
    assert length(top10) + length(next20) + length(others) == length(non_seed)
    assert Enum.any?(top10, &(&1["id"] == best.ap_id))
  end

  test "includes weight-ordered topics and human-readable content inclination on each node" do
    seed = insert_actor("https://a.example/users/seed", langs: ["en"])
    friend = insert_actor("https://b.example/users/friend", langs: ["en", "ru"])
    follow(seed, friend)

    for {topic, weight} <- [{"rust", 0.2}, {"elixir", 0.9}, {"#beam", 0.6}] do
      {:ok, _} =
        Repo.insert(
          AmicStore.ActorTopic.changeset(%AmicStore.ActorTopic{}, %{
            actor_id: friend.id,
            topic: topic,
            weight: weight
          })
        )
    end

    {:ok, payload} = PublicGraph.build(seed.ap_id, limit: 10)
    by_id = Map.new(payload["nodes"], &{&1["id"], &1})

    assert by_id[friend.ap_id]["topics"] == ["elixir", "#beam", "rust"]
    assert by_id[friend.ap_id]["inclination"] == "Inclines towards elixir, #beam, and rust"
    assert by_id[seed.ap_id]["inclination"] =~ "Posts in en"
  end

  test "prefers persisted LLM content_summary over keyword inclination" do
    seed = insert_actor("https://a.example/users/seed", langs: ["en"])

    friend =
      insert_actor("https://b.example/users/summarised",
        langs: ["ru"],
        content_summary: "Posts about Linux kernels, Rust tooling, and photography."
      )

    follow(seed, friend)

    {:ok, payload} = PublicGraph.build(seed.ap_id, limit: 10)
    by_id = Map.new(payload["nodes"], &{&1["id"], &1})

    assert by_id[friend.ap_id]["inclination"] ==
             "Posts about Linux kernels, Rust tooling, and photography."
  end

  test "queues profile backfill for unprofiled non-seed neighbourhood actors" do
    seed = insert_actor("https://a.example/users/seed")
    profiled = insert_actor("https://b.example/users/profiled")
    unprofiled = insert_actor("https://c.example/users/unprofiled")

    follow(seed, profiled)
    follow(profiled, unprofiled)

    {:ok, _} =
      Repo.insert(
        AmicStore.ActorTopic.changeset(%AmicStore.ActorTopic{}, %{
          actor_id: profiled.id,
          topic: "elixir",
          weight: 1.0
        })
      )

    # `profiled` has topics but no summary yet, so it is still queued: the
    # summary is what the graph displays as `inclination`.
    parent = self()

    {:ok, _payload} =
      PublicGraph.build(seed.ap_id,
        limit: 10,
        profile_enqueue: fn ap_id -> send(parent, {:profile_queued, ap_id}) end
      )

    assert_received {:profile_queued, "https://c.example/users/unprofiled"}
    assert_received {:profile_queued, "https://b.example/users/profiled"}
    refute_received {:profile_queued, "https://a.example/users/seed"}
  end

  test "queues profiling for a node whose summary is stale or missing" do
    seed = insert_actor("https://a.example/users/seed")
    stale = insert_actor("https://b.example/users/stale")
    fresh = insert_actor("https://c.example/users/fresh")

    follow(seed, stale)
    follow(seed, fresh)

    # Both have topics, so the old rule would skip them.
    for actor <- [stale, fresh] do
      {:ok, _} =
        Repo.insert(
          AmicStore.ActorTopic.changeset(%AmicStore.ActorTopic{}, %{
            actor_id: actor.id,
            topic: "elixir",
            weight: 1.0
          })
        )
    end

    # `stale` was summarised long ago; `fresh` was summarised just now.
    old = DateTime.utc_now() |> DateTime.add(-30 * 86_400, :second) |> DateTime.truncate(:second)

    {:ok, _} =
      stale
      |> Actor.changeset(%{content_summary: "Old summary", summary_updated_at: old})
      |> Repo.update()

    {:ok, _} =
      fresh
      |> Actor.changeset(%{
        content_summary: "Fresh summary",
        summary_updated_at: DateTime.truncate(DateTime.utc_now(), :second)
      })
      |> Repo.update()

    parent = self()

    {:ok, _payload} =
      PublicGraph.build(seed.ap_id,
        limit: 10,
        profile_enqueue: fn ap_id -> send(parent, {:profile_queued, ap_id}) end
      )

    assert_received {:profile_queued, "https://b.example/users/stale"}
    refute_received {:profile_queued, "https://c.example/users/fresh"}
  end

  test "queues uncrawled first-circle neighbours even when suggestions already exist" do
    now = DateTime.truncate(DateTime.utc_now(), :second)
    seed = insert_actor("https://a.example/users/seed")
    crawled_friend = insert_actor("https://b.example/users/crawled_friend")
    uncrawled_friend = insert_actor("https://c.example/users/uncrawled_friend")
    fof = insert_actor("https://d.example/users/fof")

    {:ok, _} =
      crawled_friend
      |> Actor.changeset(%{indexed_at: now, follows_crawled_at: now})
      |> Repo.update()

    follow(seed, crawled_friend)
    follow(seed, uncrawled_friend)
    follow(crawled_friend, fof)

    parent = self()

    enqueuer = fn url ->
      send(parent, {:first_circle_queued, url})
      {:queued, url}
    end

    {:ok, payload} = PublicGraph.build(seed.ap_id, limit: 10, enqueue: enqueuer)

    assert Enum.any?(payload["suggestions"], &(&1["actor"] == fof.ap_id))
    assert_received {:first_circle_queued, "https://c.example/users/uncrawled_friend"}
    refute_received {:first_circle_queued, "https://b.example/users/crawled_friend"}
  end

  test "each suggestion carries a summary of the suggested author's content" do
    seed = insert_actor("https://a.example/users/seed")
    friend = insert_actor("https://b.example/users/friend")
    fof = insert_actor("https://b.example/users/fof", content_summary: "Writes about compilers")
    follow(seed, friend)
    follow(friend, fof)

    {:ok, payload} = PublicGraph.build(seed.ap_id, limit: 10)

    suggestion = Enum.find(payload["suggestions"], &(&1["actor"] == fof.ap_id))
    assert suggestion["summary"] == "Writes about compilers"
  end

  test "a suggestion without a stored summary falls back to its inclination" do
    seed = insert_actor("https://a.example/users/seed")
    friend = insert_actor("https://b.example/users/friend")
    fof = insert_actor("https://b.example/users/fof", langs: ["ca"])
    follow(seed, friend)
    follow(friend, fof)

    {:ok, payload} = PublicGraph.build(seed.ap_id, limit: 10)

    suggestion = Enum.find(payload["suggestions"], &(&1["actor"] == fof.ap_id))
    assert is_binary(suggestion["summary"])
    assert suggestion["summary"] != ""
  end
end
