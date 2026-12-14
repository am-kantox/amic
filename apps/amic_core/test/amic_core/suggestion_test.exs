defmodule AmicCore.SuggestionTest do
  use ExUnit.Case, async: true

  alias AmicCore.Suggestion

  @alice "https://mastodon.example/users/alice"

  describe "new/3" do
    test "builds items from ranked results" do
      ranked = [{"https://a.example/bob", 0.9, ["shares subscriptions"]}]
      coll = Suggestion.new(@alice, ranked)

      assert length(coll.items) == 1
      assert hd(coll.items).actor == "https://a.example/bob"
      assert hd(coll.items).reasons == ["shares subscriptions"]
    end

    test "sorts by descending confidence" do
      ranked = [
        {"https://a.example/low", 0.1, ["r"]},
        {"https://b.example/high", 0.9, ["r"]},
        {"https://c.example/mid", 0.5, ["r"]}
      ]

      coll = Suggestion.new(@alice, ranked)
      confidences = Enum.map(coll.items, & &1.confidence)

      assert confidences == Enum.sort(confidences, :desc)
    end

    test "normalises confidence into 0.0..1.0" do
      ranked = [
        {"https://a.example/a", 10.0, ["r"]},
        {"https://b.example/b", 5.0, ["r"]}
      ]

      coll = Suggestion.new(@alice, ranked)

      Enum.each(coll.items, fn item ->
        assert item.confidence >= 0.0
        assert item.confidence <= 1.0
      end)
    end

    test "the top item has confidence 1.0 when scores span a range" do
      ranked = [
        {"https://a.example/a", 10.0, ["r"]},
        {"https://b.example/b", 5.0, ["r"]}
      ]

      assert hd(Suggestion.new(@alice, ranked).items).confidence == 1.0
    end

    test "collapses to 0.0 when every score is non-positive" do
      ranked = [
        {"https://a.example/a", -1.0, ["r"]},
        {"https://b.example/b", -2.0, ["r"]}
      ]

      coll = Suggestion.new(@alice, ranked)

      Enum.each(coll.items, fn item ->
        assert item.confidence >= 0.0
      end)
    end

    test "handles an empty result" do
      coll = Suggestion.new(@alice, [])
      assert coll.items == []
    end

    test "handles a single result" do
      coll = Suggestion.new(@alice, [{"https://a.example/bob", 0.5, ["r"]}])
      assert length(coll.items) == 1
      assert hd(coll.items).confidence == 1.0
    end
  end

  describe "per-instance cap" do
    test "sorts by descending confidence before applying per-instance cap" do
      ranked = [
        {"https://same.example/low1", 0.1, ["r"]},
        {"https://same.example/low2", 0.2, ["r"]},
        {"https://same.example/low3", 0.3, ["r"]},
        {"https://same.example/high", 0.9, ["r"]}
      ]

      coll = Suggestion.new(@alice, ranked)
      actors = Enum.map(coll.items, & &1.actor)
      assert "https://same.example/high" in actors
      refute "https://same.example/low1" in actors
    end

    test "fills empty reasons with a fallback so FEP-7e9f non-empty invariant holds" do
      coll = Suggestion.new(@alice, [{"https://a.example/bob", 0.9, []}])
      assert hd(coll.items).reasons != []
    end

    test "limits suggestions from one instance" do
      ranked =
        for i <- 1..10 do
          {"https://same.example/user#{i}", 1.0 - i / 100, ["r"]}
        end

      coll = Suggestion.new(@alice, ranked)
      assert length(coll.items) == 3
    end

    test "keeps suggestions from other instances" do
      ranked = [
        {"https://a.example/1", 0.9, ["r"]},
        {"https://a.example/2", 0.8, ["r"]},
        {"https://a.example/3", 0.7, ["r"]},
        {"https://a.example/4", 0.6, ["r"]},
        {"https://b.example/1", 0.5, ["r"]}
      ]

      coll = Suggestion.new(@alice, ranked)
      hosts = Enum.map(coll.items, &Suggestion.host_of(&1.actor))

      assert Enum.count(hosts, &(&1 == "a.example")) == 3
      assert Enum.count(hosts, &(&1 == "b.example")) == 1
    end

    test "is configurable" do
      ranked =
        for i <- 1..10 do
          {"https://same.example/user#{i}", 1.0 - i / 100, ["r"]}
        end

      coll = Suggestion.new(@alice, ranked, max_per_instance: 1)
      assert length(coll.items) == 1
    end
  end

  describe "host_of/1" do
    test "extracts the host" do
      assert Suggestion.host_of("https://mastodon.example/users/alice") == "mastodon.example"
    end

    test "falls back for unparseable ids" do
      assert Suggestion.host_of("not a url") == "unknown"
    end
  end

  describe "to_map/1" do
    test "emits the FEP-7e9f shape" do
      coll =
        Suggestion.new(@alice, [{"https://a.example/bob", 0.9, ["shares subscriptions"]}],
          id: "https://amic.example/suggestions/1",
          aggregator: "https://amic.example/actor"
        )

      map = Suggestion.to_map(coll)

      assert map["type"] == "amic:SuggestionCollection"
      assert map["id"] == "https://amic.example/suggestions/1"
      assert map["attributedTo"] == "https://amic.example/actor"
      assert map["personOfInterest"] == @alice
      assert map["totalItems"] == 1

      [item] = map["orderedItems"]
      assert item["type"] == "amic:Suggestion"
      assert item["suggestion"] == "https://a.example/bob"
      assert is_float(item["confidence"])
      assert item["reason"] == ["shares subscriptions"]
    end

    test "totalItems matches the item count" do
      ranked = [
        {"https://a.example/a", 0.9, ["r"]},
        {"https://b.example/b", 0.5, ["r"]}
      ]

      map = @alice |> Suggestion.new(ranked) |> Suggestion.to_map()
      assert map["totalItems"] == length(map["orderedItems"])
    end

    test "omits nil id and aggregator" do
      map = @alice |> Suggestion.new([]) |> Suggestion.to_map()
      refute Map.has_key?(map, "id")
      refute Map.has_key?(map, "attributedTo")
    end
  end

  describe "from_map/1" do
    test "parses a FEP-7e9f collection" do
      map = %{
        "type" => "amic:SuggestionCollection",
        "personOfInterest" => @alice,
        "totalItems" => 1,
        "orderedItems" => [
          %{
            "type" => "amic:Suggestion",
            "suggestion" => "https://a.example/bob",
            "confidence" => 0.82,
            "reason" => ["shares subscriptions"]
          }
        ]
      }

      assert {:ok, coll} = Suggestion.from_map(map)
      assert coll.person_of_interest == @alice
      assert [item] = coll.items
      assert item.actor == "https://a.example/bob"
      assert item.confidence == 0.82
    end

    test "round-trips through to_map" do
      coll = Suggestion.new(@alice, [{"https://a.example/bob", 0.9, ["r"]}])
      assert {:ok, parsed} = coll |> Suggestion.to_map() |> Suggestion.from_map()
      assert length(parsed.items) == 1
      assert hd(parsed.items).actor == "https://a.example/bob"
    end

    test "rejects an unexpected type" do
      assert {:error, {:unexpected_type, "Note"}} = Suggestion.from_map(%{"type" => "Note"})
    end

    test "rejects a document with no type" do
      assert {:error, :missing_type} = Suggestion.from_map(%{})
    end
  end
end
