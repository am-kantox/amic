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
end
