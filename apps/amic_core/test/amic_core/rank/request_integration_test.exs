defmodule AmicCore.Rank.RequestIntegrationTest do
  @moduledoc """
  Tests that a FEP-7e9f request actually constrains ranking.

  A request model that does not change behaviour is decoration. These tests
  assert that languages filter, subjects filter and boost, and that the
  resulting collection satisfies the spec's invariants.
  """
  use ExUnit.Case, async: true

  alias AmicCore.{Graph, Request, Score, Suggestion}
  alias AmicCore.Rank.Walk

  @alice "https://a.example/alice"
  @friend "https://f.example/friend"

  defp graph do
    Graph.new()
    |> Graph.put_actor(id: @alice, langs: ["ca"], topics: %{"rust" => 1.0})
    |> Graph.put_actor(id: @friend, langs: ["ca"], topics: %{"rust" => 1.0})
    |> Graph.put_actor(id: "https://b.example/bob", langs: ["ca"], topics: %{"rust" => 1.0})
    |> Graph.put_actor(id: "https://c.example/carol", langs: ["en"], topics: %{"music" => 1.0})
    |> Graph.put_actor(id: "https://d.example/dave", langs: ["ca"], topics: %{"cooking" => 1.0})
    |> Graph.put_actor(id: "https://e.example/eve", langs: ["ca"], topics: %{})
    |> Graph.add_edge(@alice, @friend, :social)
    |> Graph.add_edge(@friend, "https://b.example/bob", :social)
    |> Graph.add_edge(@friend, "https://c.example/carol", :social)
    |> Graph.add_edge(@friend, "https://d.example/dave", :social)
    |> Graph.add_edge(@friend, "https://e.example/eve", :social)
  end

  defp actors(results), do: Enum.map(results, fn {actor, _} -> actor end)

  describe "rank_request/3 language filtering" do
    test "restricts to actors posting in the requested languages" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, languages: ["ca"]})
      {:ok, results} = Walk.rank_request(graph(), req)

      refute "https://c.example/carol" in actors(results)
      assert "https://b.example/bob" in actors(results)
    end

    test "an empty language set does not filter" do
      {:ok, req} = Request.new(%{person_of_interest: @alice})
      {:ok, results} = Walk.rank_request(graph(), req)

      assert "https://c.example/carol" in actors(results)
    end
  end

  describe "rank_request/3 subject filtering" do
    test "restricts to actors whose profile matches a requested subject" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, subjects: ["rust"]})
      {:ok, results} = Walk.rank_request(graph(), req)

      assert "https://b.example/bob" in actors(results)
      refute "https://d.example/dave" in actors(results)
    end

    test "keeps actors with no topic profile at all" do
      # Absence of a profile is not evidence of disinterest.
      {:ok, req} = Request.new(%{person_of_interest: @alice, subjects: ["rust"]})
      {:ok, results} = Walk.rank_request(graph(), req)

      assert "https://e.example/eve" in actors(results)
    end

    test "an empty subject set does not filter" do
      {:ok, req} = Request.new(%{person_of_interest: @alice})
      {:ok, results} = Walk.rank_request(graph(), req)

      assert "https://d.example/dave" in actors(results)
    end

    test "combines with language filtering" do
      {:ok, req} =
        Request.new(%{person_of_interest: @alice, languages: ["ca"], subjects: ["rust"]})

      {:ok, results} = Walk.rank_request(graph(), req)

      # eve has no topic profile, so she survives the subject filter by design;
      # carol (en, music) and dave (ca, cooking) are excluded.
      assert "https://b.example/bob" in actors(results)
      refute "https://c.example/carol" in actors(results)
      refute "https://d.example/dave" in actors(results)
    end
  end

  describe "subject boosting in Score" do
    test "subject_match is 0.0 when no subjects requested" do
      assert Score.subject_match(graph(), "https://b.example/bob", []) == 0.0
    end

    test "subject_match is 1.0 for full coverage" do
      assert Score.subject_match(graph(), "https://b.example/bob", ["rust"]) == 1.0
    end

    test "subject_match is fractional for partial coverage" do
      score = Score.subject_match(graph(), "https://b.example/bob", ["rust", "music"])
      assert_in_delta score, 0.5, 1.0e-9
    end

    test "subject_match is 0.0 for an actor with no profile" do
      assert Score.subject_match(graph(), "https://e.example/eve", ["rust"]) == 0.0
    end

    test "a matching subject raises the final score" do
      candidates = [{"https://b.example/bob", 0.5}, {"https://d.example/dave", 0.5}]

      without = Score.rerank(graph(), @alice, candidates, subjects: [])
      with_subject = Score.rerank(graph(), @alice, candidates, subjects: ["rust"])

      {_, score_without, _} = Enum.find(without, fn {a, _, _} -> a == "https://b.example/bob" end)

      {_, score_with, _} =
        Enum.find(with_subject, fn {a, _, _} -> a == "https://b.example/bob" end)

      assert score_with > score_without
    end
  end

  describe "request to suggestion end to end" do
    test "produces a collection satisfying the spec invariants" do
      {:ok, req} =
        Request.new(%{
          person_of_interest: @alice,
          languages: ["ca"],
          subjects: ["rust"],
          limit: 5
        })

      {:ok, candidates} = Walk.rank_request(graph(), req)

      ranked = Score.rerank(graph(), @alice, candidates, subjects: req.subjects, limit: req.limit)
      coll = Suggestion.new(@alice, ranked, aggregator: "https://amic.example/actor")
      map = Suggestion.to_map(coll)

      assert map["type"] == "amic:SuggestionCollection"
      assert map["totalItems"] == length(map["orderedItems"])

      confidences = Enum.map(map["orderedItems"], & &1["confidence"])
      assert confidences == Enum.sort(confidences, :desc)

      Enum.each(map["orderedItems"], fn item ->
        assert item["confidence"] >= 0.0
        assert item["confidence"] <= 1.0
        assert item["reason"] != []
      end)
    end

    test "never suggests the person of interest" do
      {:ok, req} = Request.new(%{person_of_interest: @alice})
      {:ok, candidates} = Walk.rank_request(graph(), req)

      refute Enum.any?(candidates, fn {actor, _} -> actor == @alice end)
    end

    test "never suggests actors the person of interest already follows (FEP-7e9f MUST NOT)" do
      {:ok, req} = Request.new(%{person_of_interest: @alice})
      {:ok, candidates} = Walk.rank_request(graph(), req)

      refute @friend in actors(candidates)
      assert "https://b.example/bob" in actors(candidates)
    end

    test "an impossible request yields an empty but valid collection" do
      {:ok, req} =
        Request.new(%{person_of_interest: @alice, languages: ["xx"], subjects: ["nothing"]})

      {:ok, candidates} = Walk.rank_request(graph(), req)
      coll = Suggestion.new(@alice, candidates)

      assert coll.items == []
      assert Suggestion.to_map(coll)["totalItems"] == 0
    end
  end
end
