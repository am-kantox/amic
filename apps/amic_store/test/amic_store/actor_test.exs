defmodule AmicStore.ActorTest do
  use AmicStore.DataCase, async: false

  alias AmicStore.Actor

  describe "changeset/2" do
    test "requires ap_id and host" do
      changeset = Actor.changeset(%Actor{}, %{})
      refute changeset.valid?
      assert %{ap_id: ["can't be blank"], host: ["can't be blank"]} = errors_on(changeset)
    end

    test "accepts a minimal actor" do
      changeset =
        Actor.changeset(%Actor{}, %{
          ap_id: "https://a.example/alice",
          host: "a.example"
        })

      assert changeset.valid?
    end

    test "defaults discoverable and active to true" do
      {:ok, actor} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{ap_id: "https://a.example/alice", host: "a.example"})
        )

      assert actor.discoverable == true
      assert actor.active == true
      assert actor.opted_out == false
    end

    test "defaults langs to an empty list" do
      {:ok, actor} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{ap_id: "https://a.example/alice", host: "a.example"})
        )

      assert actor.langs == []
    end

    test "rejects a duplicate ap_id" do
      attrs = %{ap_id: "https://a.example/alice", host: "a.example"}
      {:ok, _} = Repo.insert(Actor.changeset(%Actor{}, attrs))

      assert {:error, changeset} = Repo.insert(Actor.changeset(%Actor{}, attrs))
      assert %{ap_id: ["has already been taken"]} = errors_on(changeset)
    end
  end
end
