defmodule AmicApi.PeerTest do
  @moduledoc """
  Tests for peer summary exchange.

  The privacy boundary is the point: a summary must inform a peer without
  leaking who follows whom.
  """
  use AmicStore.DataCase, async: false

  alias AmicApi.Peer
  alias AmicCore.Summary
  alias AmicCrawl.RateLimiter
  alias AmicStore.{Actor, Repo}

  @url "https://peer.example/v1/summary"

  setup do
    start_supervised!({RateLimiter, name: :peer_limiter, rate: 1000.0, burst: 1000})
    :ok
  end

  defp insert_actor(ap_id, attrs \\ %{}) do
    {:ok, actor} =
      Repo.insert(
        Actor.changeset(%Actor{}, Map.merge(%{ap_id: ap_id, host: URI.parse(ap_id).host}, attrs))
      )

    actor
  end

  # Topics live in their own table, not on the actor row.
  defp put_topics(actor, topics) do
    Enum.each(topics, fn {topic, weight} ->
      {:ok, _} =
        Repo.insert(
          AmicStore.ActorTopic.changeset(%AmicStore.ActorTopic{}, %{
            actor_id: actor.id,
            topic: topic,
            weight: weight
          })
        )
    end)

    actor
  end

  defp summary_body do
    %{
      "type" => "amic:GraphSummary",
      "attributedTo" => "https://peer.example/actor",
      "generatedAt" => "2026-12-13T12:00:00Z",
      "actors" => 100,
      "follows" => 500,
      "topics" => %{"rust" => 40},
      "languages" => %{"ca" => 30},
      "hosts" => %{"peer.example" => 100}
    }
  end

  describe "ours/1" do
    test "summarises our own graph" do
      insert_actor("https://a.example/alice", %{langs: ["ca"]})
      insert_actor("https://a.example/bob", %{langs: ["ca"]})

      summary = Peer.ours(aggregator: "https://amic.example/actor", k: 1)

      assert summary.actors == 2
      assert summary.aggregator == "https://amic.example/actor"
      assert summary.languages["ca"] == 2
    end

    test "contains no actor ids" do
      insert_actor("https://a.example/alice")
      summary = Peer.ours(k: 1)

      refute inspect(summary) =~ "alice"
    end

    test "handles an empty store" do
      summary = Peer.ours()
      assert summary.actors == 0
    end
  end

  describe "fetch/2" do
    test "fetches and parses a peer summary" do
      client = fn _url, _opts -> {:ok, summary_body()} end

      assert {:ok, summary} = Peer.fetch(@url, http_client: client, rate_limiter: :peer_limiter)
      assert summary.actors == 100
      assert summary.topics["rust"] == 40
    end

    test "rejects a payload smuggling actor data" do
      body = Map.put(summary_body(), "actor_ids", ["https://peer.example/alice"])
      client = fn _url, _opts -> {:ok, body} end

      assert {:error, :summary_contains_actor_data} =
               Peer.fetch(@url, http_client: client, rate_limiter: :peer_limiter)
    end

    test "rejects an unexpected type" do
      client = fn _url, _opts -> {:ok, %{"type" => "Note"}} end

      assert {:error, {:unexpected_type, "Note"}} =
               Peer.fetch(@url, http_client: client, rate_limiter: :peer_limiter)
    end

    test "propagates a fetch error" do
      client = fn _url, _opts -> {:error, {:http_status, 503}} end

      assert {:error, {:http_status, 503}} =
               Peer.fetch(@url, http_client: client, rate_limiter: :peer_limiter)
    end

    test "returns :rate_limited when the peer is busy" do
      start_supervised!({RateLimiter, name: :tight, rate: 0.0001, burst: 1}, id: :tight)
      :ok = RateLimiter.acquire("peer.example", server: :tight)

      assert {:error, :rate_limited} =
               Peer.fetch(@url,
                 http_client: fn _, _ -> {:ok, summary_body()} end,
                 rate_limiter: :tight
               )
    end
  end

  describe "fetch_and_merge/2" do
    test "merges several peers" do
      client = fn _url, _opts -> {:ok, summary_body()} end

      merged =
        Peer.fetch_and_merge([@url, @url],
          http_client: client,
          rate_limiter: :peer_limiter
        )

      assert merged.actors == 200
      assert merged.topics["rust"] == 80
    end

    test "skips a failing peer rather than aborting" do
      client = fn
        "https://good.example/s", _ -> {:ok, summary_body()}
        _, _ -> {:error, {:http_status, 503}}
      end

      merged =
        Peer.fetch_and_merge(["https://good.example/s", "https://bad.example/s"],
          http_client: client,
          rate_limiter: :peer_limiter
        )

      assert merged.actors == 100
    end

    test "an empty list yields an empty summary" do
      assert Peer.fetch_and_merge([], rate_limiter: :peer_limiter).actors == 0
    end
  end

  describe "round trip" do
    test "our summary can be parsed back by a peer" do
      insert_actor("https://a.example/alice", %{langs: ["ca"]}) |> put_topics(%{"rust" => 1.0})
      insert_actor("https://a.example/bob", %{langs: ["ca"]}) |> put_topics(%{"rust" => 1.0})

      ours = Peer.ours(k: 1) |> Summary.to_map()
      client = fn _url, _opts -> {:ok, ours} end

      assert {:ok, parsed} = Peer.fetch(@url, http_client: client, rate_limiter: :peer_limiter)
      assert parsed.actors == 2
      assert parsed.topics["rust"] == 2
    end
  end
end
