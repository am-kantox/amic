defmodule AmicApi.SearchTest do
  @moduledoc """
  Tests for actor lookup.

  The GUI needs to turn a handle into an ActivityPub id. Matching is deliberately
  exact and prefix-based: fuzzy matching over a partial corpus produces confident
  wrong answers ("no such actor") when the actor simply was not crawled.
  """
  use AmicStore.DataCase, async: false

  alias AmicApi.Search
  alias AmicStore.{Actor, Repo}

  defp insert_actor(ap_id, username) do
    {:ok, actor} =
      Repo.insert(
        Actor.changeset(%Actor{}, %{
          ap_id: ap_id,
          host: URI.parse(ap_id).host,
          preferred_username: username
        })
      )

    actor
  end

  setup do
    insert_actor("https://mastodon.example/users/alice", "alice")
    insert_actor("https://mastodon.example/users/alicia", "alicia")
    insert_actor("https://fosstodon.org/users/bob", "bob")
    :ok
  end

  describe "actors/2" do
    test "finds by exact ap_id" do
      [first | _] = Search.actors("https://fosstodon.org/users/bob")
      assert first["id"] == "https://fosstodon.org/users/bob"
    end

    test "finds by username substring" do
      results = Search.actors("alice")
      ids = Enum.map(results, & &1["id"])

      assert "https://mastodon.example/users/alice" in ids
      # "alicia" does not contain "alice", so it is not a match — the search is
      # a substring match, not a fuzzy one.
      refute "https://mastodon.example/users/alicia" in ids
    end

    test "finds both actors sharing a prefix" do
      ids = Search.actors("ali") |> Enum.map(& &1["id"])

      assert "https://mastodon.example/users/alice" in ids
      assert "https://mastodon.example/users/alicia" in ids
    end

    test "finds by host" do
      results = Search.actors("fosstodon")
      ids = Enum.map(results, & &1["id"])

      assert "https://fosstodon.org/users/bob" in ids
    end

    test "strips a leading @ from a handle" do
      results = Search.actors("@alice")
      assert Enum.any?(results, &(&1["id"] == "https://mastodon.example/users/alice"))
    end

    test "is case-insensitive" do
      assert Search.actors("ALICE") != []
    end

    test "returns an empty list for a blank query" do
      assert Search.actors("") == []
      assert Search.actors("   ") == []
    end

    test "returns an empty list for no match" do
      assert Search.actors("zzzznotfound") == []
    end

    test "respects the limit" do
      assert length(Search.actors("mastodon", limit: 1)) == 1
    end

    test "ranks an exact id first" do
      [first | _] = Search.actors("https://mastodon.example/users/alicia")
      assert first["id"] == "https://mastodon.example/users/alicia"
    end

    test "builds a readable label" do
      [first | _] = Search.actors("bob")
      assert first["label"] == "@bob@fosstodon.org"
    end

    test "does not treat % as a wildcard" do
      # A user typing `%` should not match everything.
      assert Search.actors("%") == []
    end

    test "does not treat _ as a wildcard" do
      assert Search.actors("_") == []
    end

    test "handles non-binary input" do
      assert Search.actors(nil) == []
    end
  end
end
