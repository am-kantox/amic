defmodule AmicStore.OptOutTest do
  use AmicStore.DataCase, async: false

  alias AmicStore.{Actor, Follow, GraphLoader, OptOut, OptOutEntry, Repo}

  @alice "https://a.example/alice"
  @bob "https://b.example/bob"

  defp insert_actor(ap_id) do
    {:ok, actor} =
      Repo.insert(Actor.changeset(%Actor{}, %{ap_id: ap_id, host: URI.parse(ap_id).host}))

    actor
  end

  describe "register/1" do
    test "records an opt-out" do
      assert :ok = OptOut.register(@alice)
      assert OptOut.opted_out?(@alice)
    end

    test "is idempotent" do
      assert :ok = OptOut.register(@alice)
      assert :ok = OptOut.register(@alice)
      assert Repo.aggregate(OptOutEntry, :count) == 1
    end

    test "works for an actor we have never crawled" do
      assert :ok = OptOut.register("https://never.example/x")
      assert OptOut.opted_out?("https://never.example/x")
    end
  end

  describe "opted_out?/1" do
    test "false for an actor that has not opted out" do
      refute OptOut.opted_out?(@alice)
    end

    test "false for an unknown actor" do
      refute OptOut.opted_out?("https://nope.example/x")
    end
  end

  describe "all/0" do
    test "returns every opted-out id" do
      :ok = OptOut.register(@alice)
      :ok = OptOut.register(@bob)

      assert Enum.sort(OptOut.all()) == [@alice, @bob]
    end

    test "returns an empty list when nobody has opted out" do
      assert OptOut.all() == []
    end
  end

  describe "revoke/1" do
    test "removes the opt-out" do
      :ok = OptOut.register(@alice)
      assert :ok = OptOut.revoke(@alice)
      refute OptOut.opted_out?(@alice)
    end

    test "is a no-op for an actor that never opted out" do
      assert :ok = OptOut.revoke(@alice)
    end
  end

  describe "enforcement in GraphLoader" do
    test "an opted-out actor is marked in the loaded graph" do
      insert_actor(@alice)
      :ok = OptOut.register(@alice)

      graph = GraphLoader.load()
      refute AmicCore.Graph.suggestable?(graph, @alice)
    end

    test "opting out overrides an actor row that says otherwise" do
      # The actor row predates the opt-out; the registry is authoritative.
      insert_actor(@alice)
      :ok = OptOut.register(@alice)

      graph = GraphLoader.load()
      assert graph.actors[@alice].opted_out
    end

    test "an opted-out actor is excluded from the neighbourhood graph" do
      alice = insert_actor(@alice)
      bob = insert_actor(@bob)

      {:ok, _} =
        Repo.insert(Follow.changeset(%Follow{}, %{follower_id: alice.id, followee_id: bob.id}))

      :ok = OptOut.register(@bob)

      {:ok, graph} = GraphLoader.load_neighbourhood(@alice, 2)
      refute AmicCore.Graph.suggestable?(graph, @bob)
    end

    test "an opted-out actor never appears in ranking results" do
      alice = insert_actor(@alice)
      bob = insert_actor(@bob)

      {:ok, _} =
        Repo.insert(Follow.changeset(%Follow{}, %{follower_id: alice.id, followee_id: bob.id}))

      :ok = OptOut.register(@bob)

      {:ok, graph} = GraphLoader.load_neighbourhood(@alice, 2)
      {:ok, results} = AmicCore.Rank.Walk.rank(graph, @alice)

      refute Enum.any?(results, fn {actor, _} -> actor == @bob end)
    end
  end
end
