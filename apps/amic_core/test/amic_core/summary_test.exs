defmodule AmicCore.SummaryTest do
  @moduledoc """
  Tests for federated graph summaries.

  The privacy guarantees are the point: a summary must let aggregators help each
  other without leaking who follows whom.
  """
  use ExUnit.Case, async: true

  alias AmicCore.{Graph, Summary}

  defp graph do
    Graph.new()
    |> Graph.put_actor(
      id: "https://a.example/alice",
      host: "a.example",
      langs: ["ca"],
      topics: %{"rust" => 1.0}
    )
    |> Graph.put_actor(
      id: "https://a.example/bob",
      host: "a.example",
      langs: ["ca"],
      topics: %{"rust" => 1.0}
    )
    |> Graph.put_actor(
      id: "https://b.example/carol",
      host: "b.example",
      langs: ["en"],
      topics: %{"music" => 1.0}
    )
    |> Graph.put_actor(
      id: "https://tiny.example/dave",
      host: "tiny.example",
      langs: ["en"],
      topics: %{"music" => 1.0}
    )
    |> Graph.add_edge("https://a.example/alice", "https://a.example/bob", :social)
  end

  describe "build/2" do
    test "reports corpus size" do
      summary = Summary.build(graph())
      assert summary.actors == 4
      assert summary.follows == 1
    end

    test "counts topics across the corpus" do
      summary = Summary.build(graph())
      assert summary.topics == %{"rust" => 2, "music" => 2}
    end

    test "counts languages" do
      summary = Summary.build(graph())
      assert summary.languages == %{"ca" => 2, "en" => 2}
    end

    test "counts hosts above the k floor" do
      summary = Summary.build(graph(), k: 2)
      assert summary.hosts["a.example"] == 2
    end

    test "buckets hosts below the k floor into 'other'" do
      summary = Summary.build(graph(), k: 2)

      # b.example and tiny.example each have one actor.
      refute Map.has_key?(summary.hosts, "b.example")
      refute Map.has_key?(summary.hosts, "tiny.example")
      assert summary.hosts["other"] == 2
    end

    test "a k of 1 keeps every host" do
      summary = Summary.build(graph(), k: 1)
      assert summary.hosts["b.example"] == 1
      refute Map.has_key?(summary.hosts, "other")
    end

    test "records the aggregator and timestamp" do
      now = ~U[2026-12-13 12:00:00Z]
      summary = Summary.build(graph(), aggregator: "https://amic.example/actor", now: now)

      assert summary.aggregator == "https://amic.example/actor"
      assert summary.generated_at == "2026-12-13T12:00:00Z"
    end

    test "handles an empty graph" do
      summary = Summary.build(Graph.new())
      assert summary.actors == 0
      assert summary.topics == %{}
      assert summary.hosts == %{}
    end
  end

  describe "privacy" do
    test "contains no actor ids" do
      summary = Summary.build(graph())
      rendered = inspect(summary)

      refute rendered =~ "alice"
      refute rendered =~ "bob"
      refute rendered =~ "carol"
    end

    test "contains no edges" do
      summary = Summary.build(graph())
      refute Map.has_key?(summary, :edges)
      refute Map.has_key?(summary, :follows_list)
    end

    test "safe?/1 accepts a well-formed summary" do
      assert Summary.safe?(Summary.build(graph()))
    end

    test "safe?/1 rejects a summary carrying actor data" do
      refute Summary.safe?(%{actors: 1, edges: [{"a", "b"}]})
      refute Summary.safe?(%{actors: 1, actor_ids: ["a"]})
    end

    test "from_map/1 rejects a payload smuggling actor data" do
      payload = %{
        "type" => "amic:GraphSummary",
        "actors" => 2,
        "actor_ids" => ["https://a.example/alice"]
      }

      assert {:error, :summary_contains_actor_data} = Summary.from_map(payload)
    end
  end

  describe "to_map/1 and from_map/1" do
    test "emits the FEP-7e9f shape" do
      map = graph() |> Summary.build(aggregator: "https://amic.example/actor") |> Summary.to_map()

      assert map["type"] == "amic:GraphSummary"
      assert map["attributedTo"] == "https://amic.example/actor"
      assert map["actors"] == 4
      assert is_map(map["topics"])
    end

    test "round-trips" do
      original = Summary.build(graph(), aggregator: "https://amic.example/actor")
      assert {:ok, parsed} = original |> Summary.to_map() |> Summary.from_map()

      assert parsed.actors == original.actors
      assert parsed.topics == original.topics
      assert parsed.hosts == original.hosts
    end

    test "rejects an unexpected type" do
      assert {:error, {:unexpected_type, "Note"}} = Summary.from_map(%{"type" => "Note"})
    end

    test "rejects a document with no type" do
      assert {:error, :missing_type} = Summary.from_map(%{})
    end
  end

  describe "merge/1" do
    test "sums corpus sizes" do
      a = Summary.build(graph())
      b = Summary.build(graph())

      merged = Summary.merge([a, b])
      assert merged.actors == 8
      assert merged.follows == 2
    end

    test "adds topic counts" do
      a = Summary.build(graph())
      b = Summary.build(graph())

      merged = Summary.merge([a, b])
      assert merged.topics["rust"] == 4
    end

    test "adds host counts" do
      a = Summary.build(graph(), k: 2)
      b = Summary.build(graph(), k: 2)

      merged = Summary.merge([a, b])
      assert merged.hosts["a.example"] == 4
    end

    test "handles an empty list" do
      assert Summary.merge([]).actors == 0
    end

    test "a single summary is returned unchanged in substance" do
      a = Summary.build(graph())
      merged = Summary.merge([a])

      assert merged.actors == a.actors
      assert merged.topics == a.topics
    end
  end
end
