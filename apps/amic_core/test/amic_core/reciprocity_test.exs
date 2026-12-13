defmodule AmicCore.ReciprocityTest do
  @moduledoc """
  Tests for reciprocity suggestions.

  The signal is a one-way inbound follow: the account already chose the seed, so
  the only question is whether the seed noticed.
  """
  use ExUnit.Case, async: true

  alias AmicCore.{Graph, Reciprocity}

  @seed "https://a.example/seed"

  defp graph do
    Graph.new()
    |> Graph.put_actor(id: @seed, topics: %{"rust" => 1.0}, langs: ["ca"])
    |> Graph.put_actor(id: "https://b.example/follower", topics: %{"rust" => 1.0}, langs: ["ca"])
    |> Graph.put_actor(id: "https://c.example/stranger", topics: %{"music" => 1.0}, langs: ["ca"])
    |> Graph.put_actor(id: "https://d.example/followed", topics: %{"rust" => 1.0}, langs: ["ca"])
    # follower follows the seed; the seed does not follow back.
    |> Graph.add_edge("https://b.example/follower", @seed, :social)
    # the seed follows "followed" and it follows back — already mutual, not a
    # reciprocity candidate.
    |> Graph.add_edge(@seed, "https://d.example/followed", :social)
    |> Graph.add_edge("https://d.example/followed", @seed, :social)
    # stranger has no relationship at all.
    |> Graph.add_edge("https://c.example/stranger", "https://d.example/followed", :social)
  end

  describe "suggest/3" do
    test "surfaces an account that follows the seed without a follow back" do
      [{actor, score, reasons}] = Reciprocity.suggest(graph(), @seed)

      assert actor == "https://b.example/follower"
      assert score > 0.0
      assert Enum.any?(reasons, fn r -> r =~ "follows you" end)
    end

    test "excludes accounts the seed already follows" do
      actors = Reciprocity.suggest(graph(), @seed) |> Enum.map(&elem(&1, 0))
      refute "https://d.example/followed" in actors
    end

    test "excludes accounts with no relationship to the seed" do
      actors = Reciprocity.suggest(graph(), @seed) |> Enum.map(&elem(&1, 0))
      refute "https://c.example/stranger" in actors
    end

    test "never suggests the seed itself" do
      actors = Reciprocity.suggest(graph(), @seed) |> Enum.map(&elem(&1, 0))
      refute @seed in actors
    end

    test "returns an empty list when nobody follows the seed" do
      lonely = Graph.new() |> Graph.put_actor(id: @seed)
      assert Reciprocity.suggest(lonely, @seed) == []
    end

    test "results are sorted descending" do
      scores = Reciprocity.suggest(graph(), @seed) |> Enum.map(&elem(&1, 1))
      assert scores == Enum.sort(scores, :desc)
    end

    test "respects the limit" do
      assert length(Reciprocity.suggest(graph(), @seed, limit: 0)) == 0
    end

    test "is deterministic" do
      assert Reciprocity.suggest(graph(), @seed) == Reciprocity.suggest(graph(), @seed)
    end
  end

  describe "filtering" do
    test "excludes opted-out followers" do
      g =
        graph()
        |> Graph.put_actor(id: "https://b.example/follower", opted_out: true)

      assert Reciprocity.suggest(g, @seed) == []
    end

    test "excludes non-discoverable followers" do
      g =
        graph()
        |> Graph.put_actor(id: "https://b.example/follower", discoverable: false)

      assert Reciprocity.suggest(g, @seed) == []
    end

    test "excludes inactive followers" do
      g =
        graph()
        |> Graph.put_actor(id: "https://b.example/follower", active?: false)

      assert Reciprocity.suggest(g, @seed) == []
    end

    test "applies the language filter" do
      g =
        graph()
        |> Graph.put_actor(id: "https://b.example/follower", langs: ["en"])

      assert Reciprocity.suggest(g, @seed, langs: ["ca"]) == []
    end

    test "keeps a follower whose language matches" do
      g =
        graph()
        |> Graph.put_actor(id: "https://b.example/follower", langs: ["ca"])

      assert [_] = Reciprocity.suggest(g, @seed, langs: ["ca"])
    end
  end

  describe "scoring" do
    test "an interaction raises the score above a bare follow" do
      bare = Reciprocity.suggest(graph(), @seed) |> hd() |> elem(1)

      with_interaction =
        graph()
        |> Graph.add_edge("https://b.example/follower", @seed, :interaction, 1.0)
        |> Reciprocity.suggest(@seed)
        |> hd()
        |> elem(1)

      assert with_interaction > bare
    end

    test "an interaction is mentioned in the reasons" do
      [{_actor, _score, reasons}] =
        graph()
        |> Graph.add_edge("https://b.example/follower", @seed, :interaction, 1.0)
        |> Reciprocity.suggest(@seed)

      assert Enum.any?(reasons, fn r -> r =~ "interacted" end)
    end

    test "shared subjects are mentioned in the reasons" do
      [{_actor, _score, reasons}] = Reciprocity.suggest(graph(), @seed)
      assert Enum.any?(reasons, fn r -> r =~ "rust" end)
    end
  end

  describe "pending/2" do
    test "lists followers not followed back" do
      assert Reciprocity.pending(graph(), @seed) == ["https://b.example/follower"]
    end

    test "is empty when everyone is followed back" do
      g =
        Graph.new()
        |> Graph.put_actor(id: @seed)
        |> Graph.put_actor(id: "https://b.example/x")
        |> Graph.add_edge("https://b.example/x", @seed, :social)
        |> Graph.add_edge(@seed, "https://b.example/x", :social)

      assert Reciprocity.pending(g, @seed) == []
    end

    test "is empty for an unknown seed" do
      assert Reciprocity.pending(graph(), "https://nope.example/x") == []
    end
  end
end
