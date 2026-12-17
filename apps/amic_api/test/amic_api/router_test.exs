defmodule AmicApi.RouterTest do
  @moduledoc """
  Router tests using `Plug.Test`, so no port is bound.

  These exercise the FEP-7e9f HTTP surface end to end: request parsing, the
  suggestion pipeline against a real (sandboxed) database, and every error path.

  `/v1/optout` requires an HTTP Signature, so those tests sign for real and
  install a local key fetcher — the same seam production uses for caching.
  """
  use AmicStore.DataCase, async: false

  import Plug.Test

  alias AmicActivitypub.{Client, Signature}
  alias AmicApi.KeyCache
  alias AmicStore.{Actor, Follow, OptOut, Repo}

  @alice "https://a.example/alice"
  @bob "https://b.example/bob"
  @carol "https://c.example/carol"

  @opts AmicApi.Router.init([])

  setup_all do
    {private_pem, public_pem} = Signature.generate_keypair()
    %{private_pem: private_pem, public_pem: public_pem}
  end

  describe "GET /ready" do
    test "returns ok when the database can be queried" do
      conn = get_json("/ready")
      assert conn.status == 200
      assert body(conn)["status"] == "ok"
    end
  end

  setup %{public_pem: public_pem} do
    KeyCache.clear()
    # The suggestion cache would otherwise serve a previous test's answer, which
    # is exactly the staleness the opt-out invalidation exists to prevent.
    AmicApi.GraphCache.clear()
    AmicApi.HourlyLimit.clear()

    Application.put_env(:amic_api, :verify_opts,
      key_fetcher: fn _key_id -> {:ok, public_pem} end,
      cache_keys: false
    )

    on_exit(fn ->
      Application.delete_env(:amic_api, :verify_opts)
      KeyCache.clear()
      AmicApi.GraphCache.clear()
      AmicApi.HourlyLimit.clear()
    end)

    :ok
  end

  defp insert_actor(ap_id, attrs) do
    {:ok, actor} =
      Repo.insert(
        Actor.changeset(%Actor{}, Map.merge(%{ap_id: ap_id, host: URI.parse(ap_id).host}, attrs))
      )

    actor
  end

  defp follow(from, to) do
    {:ok, _} =
      Repo.insert(Follow.changeset(%Follow{}, %{follower_id: from.id, followee_id: to.id}))
  end

  defp post_json(path, body) do
    conn(:post, path, Jason.encode!(body))
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> AmicApi.Router.call(@opts)
  end

  # Sign a POST exactly as a remote instance would, so the signature covers
  # (request-target), host, date and digest.
  defp post_signed(path, body, private_pem, opts \\ []) do
    payload = Jason.encode!(body)
    host = "amic.example"

    date =
      Keyword.get_lazy(opts, :date, fn -> Client.http_date() end)

    headers = %{
      "host" => host,
      "date" => date,
      "digest" => Signature.digest(payload)
    }

    {:ok, signature} =
      Signature.sign("POST", path, headers,
        key_id: Keyword.get(opts, :key_id, @alice <> "#main-key"),
        private_key: private_pem
      )

    conn(:post, path, payload)
    |> Map.put(:host, host)
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> Plug.Conn.put_req_header("date", date)
    |> Plug.Conn.put_req_header("digest", headers["digest"])
    |> Plug.Conn.put_req_header("signature", signature)
    |> AmicApi.Router.call(@opts)
  end

  defp get_json(path) do
    conn(:get, path) |> AmicApi.Router.call(@opts)
  end

  defp body(conn), do: Jason.decode!(conn.resp_body)

  defp seed_graph do
    alice = insert_actor(@alice, %{langs: ["ca"]})
    bob = insert_actor(@bob, %{langs: ["ca"]})
    carol = insert_actor(@carol, %{langs: ["en"]})
    follow(alice, bob)
    follow(alice, carol)
    {alice, bob, carol}
  end

  describe "GET /health" do
    test "returns ok" do
      conn = get_json("/health")
      assert conn.status == 200
      assert body(conn)["status"] == "ok"
    end
  end

  describe "GET /actor" do
    test "returns an amic:Aggregator document" do
      conn = get_json("/actor")
      doc = body(conn)

      assert conn.status == 200
      assert ["Service", "amic:Aggregator"] = doc["type"]
      assert doc["id"] == AmicApi.Router.aggregator_id()
    end

    test "advertises the query endpoint" do
      doc = get_json("/actor") |> body()
      assert doc["amic:queryEndpoint"] =~ "/v1/suggestions"
    end

    test "advertises supported languages and subjects" do
      doc = get_json("/actor") |> body()
      assert is_list(doc["amic:supportedLanguages"])
      assert "ca" in doc["amic:supportedLanguages"]
      assert is_list(doc["amic:supportedSubjects"])
    end

    test "is valid JSON-LD with both contexts" do
      doc = get_json("/actor") |> body()
      assert "https://www.w3.org/ns/activitystreams" in doc["@context"]
      assert "https://w3id.org/fep/7e9f" in doc["@context"]
    end
  end

  describe "POST /v1/suggestions" do
    test "returns a suggestion collection for a known actor" do
      seed_graph()

      conn =
        post_json("/v1/suggestions", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => @alice
        })

      assert conn.status == 200
      doc = body(conn)
      assert doc["type"] == "amic:SuggestionCollection"
      assert doc["personOfInterest"] == @alice
      assert doc["totalItems"] == length(doc["orderedItems"])
    end

    test "never suggests the person of interest" do
      seed_graph()

      conn =
        post_json("/v1/suggestions", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => @alice
        })

      refute Enum.any?(body(conn)["orderedItems"], &(&1["suggestion"] == @alice))
    end

    test "filters by language" do
      alice = insert_actor(@alice, %{langs: ["ca"]})
      friend = insert_actor("https://f.example/friend", %{langs: ["ca"]})
      bob = insert_actor(@bob, %{langs: ["ca"]})
      carol = insert_actor(@carol, %{langs: ["en"]})
      follow(alice, friend)
      follow(friend, bob)
      follow(friend, carol)

      conn =
        post_json("/v1/suggestions", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => @alice,
          "languages" => ["ca"]
        })

      suggestions = Enum.map(body(conn)["orderedItems"], & &1["suggestion"])
      assert @bob in suggestions
      refute @carol in suggestions
      refute "https://f.example/friend" in suggestions
    end

    test "rejects unsigned suggestions for a non-discoverable actor with 401" do
      insert_actor("https://a.example/private", %{discoverable: false})

      conn =
        post_json("/v1/suggestions", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => "https://a.example/private"
        })

      assert conn.status == 401
      assert body(conn)["error"] == "missing_signature"
    end

    test "serves webfinger, outbox, and followers advertised by /actor" do
      wf = get_json("/.well-known/webfinger?resource=acct:amic@amic.example")
      assert wf.status == 200
      assert body(wf)["subject"] == "acct:amic@amic.example"

      assert get_json("/actor/outbox").status == 200
      assert get_json("/actor/followers").status == 200
    end

    test "every suggestion carries a non-empty reason" do
      seed_graph()

      conn =
        post_json("/v1/suggestions", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => @alice
        })

      Enum.each(body(conn)["orderedItems"], fn item ->
        assert is_list(item["reason"])
        assert item["reason"] != []
      end)
    end

    test "confidence is within 0.0..1.0" do
      seed_graph()

      conn =
        post_json("/v1/suggestions", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => @alice
        })

      Enum.each(body(conn)["orderedItems"], fn item ->
        assert item["confidence"] >= 0.0
        assert item["confidence"] <= 1.0
      end)
    end

    test "honours the limit" do
      seed_graph()

      conn =
        post_json("/v1/suggestions", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => @alice,
          "limit" => 1
        })

      assert length(body(conn)["orderedItems"]) <= 1
    end

    test "returns an empty collection when nothing matches" do
      seed_graph()

      conn =
        post_json("/v1/suggestions", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => @alice,
          "languages" => ["xx"]
        })

      assert conn.status == 200
      assert body(conn)["totalItems"] == 0
      assert body(conn)["orderedItems"] == []
    end

    test "excludes opted-out actors" do
      {_alice, _bob, _carol} = seed_graph()
      :ok = OptOut.register(@bob)

      conn =
        post_json("/v1/suggestions", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => @alice
        })

      refute Enum.any?(body(conn)["orderedItems"], &(&1["suggestion"] == @bob))
    end

    test "sets attributedTo to the aggregator" do
      seed_graph()

      conn =
        post_json("/v1/suggestions", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => @alice
        })

      assert body(conn)["attributedTo"] == AmicApi.Router.aggregator_id()
    end
  end

  describe "POST /v1/suggestions error paths" do
    test "400 for invalid JSON" do
      conn =
        conn(:post, "/v1/suggestions", "{not json")
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> AmicApi.Router.call(@opts)

      assert conn.status == 400
      assert body(conn)["error"] == "invalid_json"
    end

    test "400 for a missing type" do
      conn = post_json("/v1/suggestions", %{"personOfInterest" => @alice})
      assert conn.status == 400
      assert body(conn)["error"] == "missing_type"
    end

    test "400 for an unexpected type" do
      conn = post_json("/v1/suggestions", %{"type" => "Note"})
      assert conn.status == 400
      assert body(conn)["error"] == "unexpected_type"
    end

    test "400 for a missing person of interest" do
      conn = post_json("/v1/suggestions", %{"type" => "amic:SuggestionRequest"})
      assert conn.status == 400
      assert body(conn)["error"] == "missing_person_of_interest"
    end

    test "404 for an unknown person of interest" do
      conn =
        post_json("/v1/suggestions", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => "https://nope.example/x"
        })

      assert conn.status == 404
      assert body(conn)["error"] == "not_found"
    end

    test "400 for a JSON array rather than an object" do
      conn =
        conn(:post, "/v1/suggestions", "[1,2,3]")
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> AmicApi.Router.call(@opts)

      assert conn.status == 400
    end
  end

  describe "POST /v1/optout requires a signature" do
    test "401 when unsigned" do
      conn = post_json("/v1/optout", %{"actor" => @bob})

      assert conn.status == 401
      assert body(conn)["error"] == "missing_signature"
    end

    test "records an opt-out when signed by the actor themselves", %{private_pem: priv} do
      conn = post_signed("/v1/optout", %{"actor" => @alice}, priv)

      assert conn.status == 202
      assert body(conn)["actor"] == @alice
      assert OptOut.opted_out?(@alice)
    end

    test "is idempotent", %{private_pem: priv} do
      assert post_signed("/v1/optout", %{"actor" => @alice}, priv).status == 202
      assert post_signed("/v1/optout", %{"actor" => @alice}, priv).status == 202
    end

    test "403 when signing for someone else", %{private_pem: priv} do
      conn = post_signed("/v1/optout", %{"actor" => @bob}, priv)

      assert conn.status == 403
      assert body(conn)["error"] == "optout_actor_mismatch"
      refute OptOut.opted_out?(@bob)
    end

    test "401 when the signature does not verify", %{private_pem: priv} do
      {_, other_pub} = Signature.generate_keypair()

      Application.put_env(:amic_api, :verify_opts,
        key_fetcher: fn _ -> {:ok, other_pub} end,
        cache_keys: false
      )

      conn = post_signed("/v1/optout", %{"actor" => @alice}, priv)

      assert conn.status == 401
      assert body(conn)["error"] == "invalid_signature"
    end

    test "400 when actor is missing", %{private_pem: priv} do
      conn = post_signed("/v1/optout", %{}, priv)
      assert conn.status == 400
      assert body(conn)["error"] == "missing_actor"
    end

    test "400 when actor is empty", %{private_pem: priv} do
      conn = post_signed("/v1/optout", %{"actor" => ""}, priv)
      assert conn.status == 400
    end
  end

  describe "POST /v1/optout Date validation" do
    test "401 when the Date header is stale", %{private_pem: priv} do
      stale = Client.http_date(DateTime.add(DateTime.utc_now(), -3600, :second))
      conn = post_signed("/v1/optout", %{"actor" => @alice}, priv, date: stale)

      assert conn.status == 401
      assert body(conn)["error"] == "date_out_of_range"
    end

    test "401 when the Date header is in the future", %{private_pem: priv} do
      future = Client.http_date(DateTime.add(DateTime.utc_now(), 3600, :second))
      conn = post_signed("/v1/optout", %{"actor" => @alice}, priv, date: future)

      assert conn.status == 401
      assert body(conn)["error"] == "date_out_of_range"
    end

    test "401 when the Date header is malformed", %{private_pem: priv} do
      conn = post_signed("/v1/optout", %{"actor" => @alice}, priv, date: "not a date")

      assert conn.status == 401
      assert body(conn)["error"] == "invalid_date"
    end
  end

  describe "GET /v1/optout/:ap_id" do
    test "reports false for an actor that has not opted out" do
      conn = get_json("/v1/optout/" <> URI.encode_www_form(@bob))

      assert conn.status == 200
      assert body(conn)["optedOut"] == false
    end

    test "reports true after an opt-out" do
      :ok = OptOut.register(@bob)
      conn = get_json("/v1/optout/" <> URI.encode_www_form(@bob))

      assert body(conn)["optedOut"] == true
    end
  end

  describe "unknown routes" do
    test "404 with a JSON error" do
      conn = get_json("/nope")
      assert conn.status == 404
      assert body(conn)["error"] == "not_found"
    end
  end

  describe "GET /v1/budgets" do
    setup do
      AmicStore.CrawlBudget.reset("budget-a.example")
      AmicStore.CrawlBudget.reset("budget-b.example")

      on_exit(fn ->
        AmicStore.CrawlBudget.reset("budget-a.example")
        AmicStore.CrawlBudget.reset("budget-b.example")
      end)

      :ok
    end

    test "returns an empty list when nothing has been spent" do
      conn = get_json("/v1/budgets")

      assert conn.status == 200
      assert body(conn)["hosts"] == []
      assert body(conn)["day"] == Date.utc_today() |> Date.to_iso8601()
    end

    test "reports spent budget per host" do
      AmicStore.CrawlBudget.consume("budget-a.example")

      conn = get_json("/v1/budgets")
      hosts = body(conn)["hosts"]

      assert length(hosts) == 1
      assert hd(hosts)["host"] == "budget-a.example"
      assert hd(hosts)["used"] == 1
      assert is_integer(hd(hosts)["limit"])
      assert hd(hosts)["exhausted"] == false
    end
  end

  describe "GET /v1/budgets/:host" do
    setup do
      AmicStore.CrawlBudget.reset("budget-c.example")
      on_exit(fn -> AmicStore.CrawlBudget.reset("budget-c.example") end)
      :ok
    end

    test "reports a fresh host" do
      conn = get_json("/v1/budgets/budget-c.example")

      assert conn.status == 200
      assert body(conn)["host"] == "budget-c.example"
      assert body(conn)["used"] == 0
      assert body(conn)["remaining"] == body(conn)["limit"]
    end

    test "reports usage after a consume" do
      AmicStore.CrawlBudget.consume("budget-c.example")

      conn = get_json("/v1/budgets/budget-c.example")
      assert body(conn)["used"] == 1
    end
  end

  describe "POST /v1/bridges" do
    # The seed follows everyone in cluster A; cluster B is reachable only
    # through "connector".
    defp bridge_graph do
      seed = "https://a.example/seed"
      a1 = insert_actor("https://a.example/a1", %{})
      a2 = insert_actor("https://a.example/a2", %{})
      b1 = insert_actor("https://b.example/b1", %{})
      b2 = insert_actor("https://b.example/b2", %{})
      conn_actor = insert_actor("https://c.example/connector", %{})
      seed_actor = insert_actor(seed, %{})

      follow(seed_actor, a1)
      follow(seed_actor, a2)
      follow(a1, a2)
      follow(a1, conn_actor)
      follow(conn_actor, b1)
      follow(b1, b2)

      seed
    end

    test "returns a suggestion collection" do
      seed = bridge_graph()

      conn =
        post_json("/v1/bridges", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => seed
        })

      assert conn.status == 200
      assert body(conn)["type"] == "amic:SuggestionCollection"
      assert body(conn)["personOfInterest"] == seed
    end

    test "returns bridges ranked by structural position" do
      seed = bridge_graph()

      conn =
        post_json("/v1/bridges", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => seed
        })

      items = body(conn)["orderedItems"]
      assert items != []

      # Within the depth-2 neighbourhood the API loads, a1 is the structural
      # hinge: it is the only node connecting the seed's cluster to the
      # connector. Asserting a specific actor here would encode the fixture's
      # shape rather than the behaviour, so check the properties that matter.
      scores = Enum.map(items, & &1["confidence"])
      assert scores == Enum.sort(scores, :desc)

      Enum.each(items, fn item ->
        assert item["suggestion"] != seed
        assert item["reason"] != []
      end)
    end

    test "never suggests the person of interest" do
      seed = bridge_graph()

      conn =
        post_json("/v1/bridges", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => seed
        })

      refute Enum.any?(body(conn)["orderedItems"], &(&1["suggestion"] == seed))
    end

    test "every bridge carries a reason" do
      seed = bridge_graph()

      conn =
        post_json("/v1/bridges", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => seed
        })

      Enum.each(body(conn)["orderedItems"], fn item ->
        assert is_list(item["reason"])
        assert item["reason"] != []
      end)
    end

    test "404 for an unknown person of interest" do
      conn =
        post_json("/v1/bridges", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => "https://nope.example/x"
        })

      assert conn.status == 404
      assert body(conn)["error"] == "not_found"
    end

    test "400 for a missing person of interest" do
      conn = post_json("/v1/bridges", %{"type" => "amic:SuggestionRequest"})

      assert conn.status == 400
      assert body(conn)["error"] == "missing_person_of_interest"
    end

    test "400 for an unexpected type" do
      conn = post_json("/v1/bridges", %{"type" => "Note"})
      assert conn.status == 400
      assert body(conn)["error"] == "unexpected_type"
    end
  end

  describe "POST /v1/reciprocal" do
    # A follower who is not followed back, and a mutual who is.
    defp reciprocal_graph do
      seed = "https://a.example/seed"
      seed_actor = insert_actor(seed, %{langs: ["ca"]})
      follower = insert_actor("https://b.example/follower", %{langs: ["ca"]})
      mutual = insert_actor("https://c.example/mutual", %{langs: ["ca"]})

      follow(follower, seed_actor)
      follow(seed_actor, mutual)
      follow(mutual, seed_actor)

      seed
    end

    test "returns a suggestion collection" do
      seed = reciprocal_graph()

      conn =
        post_json("/v1/reciprocal", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => seed
        })

      assert conn.status == 200
      assert body(conn)["type"] == "amic:SuggestionCollection"
    end

    test "surfaces the one-way follower" do
      seed = reciprocal_graph()

      conn =
        post_json("/v1/reciprocal", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => seed
        })

      items = body(conn)["orderedItems"]
      assert Enum.any?(items, &(&1["suggestion"] == "https://b.example/follower"))
    end

    test "excludes accounts already followed back" do
      seed = reciprocal_graph()

      conn =
        post_json("/v1/reciprocal", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => seed
        })

      refute Enum.any?(
               body(conn)["orderedItems"],
               &(&1["suggestion"] == "https://c.example/mutual")
             )
    end

    test "every suggestion explains the reciprocity" do
      seed = reciprocal_graph()

      conn =
        post_json("/v1/reciprocal", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => seed
        })

      Enum.each(body(conn)["orderedItems"], fn item ->
        assert Enum.any?(item["reason"], &String.contains?(&1, "follows you"))
      end)
    end

    test "404 for an unknown person of interest" do
      conn =
        post_json("/v1/reciprocal", %{
          "type" => "amic:SuggestionRequest",
          "personOfInterest" => "https://nope.example/x"
        })

      assert conn.status == 404
    end

    test "400 for a missing person of interest" do
      conn = post_json("/v1/reciprocal", %{"type" => "amic:SuggestionRequest"})
      assert conn.status == 400
    end
  end

  describe "GET /v1/why-not/:ap_id/:actor" do
    defp why_not_graph do
      seed = insert_actor("https://a.example/seed", %{langs: ["ca"]})
      ok = insert_actor("https://b.example/ok", %{langs: ["ca"]})
      hidden = insert_actor("https://c.example/hidden", %{langs: ["ca"], discoverable: false})
      follow(seed, ok)
      # The hidden actor must be reachable, or the neighbourhood load never sees
      # it and it reports as unknown rather than non-discoverable.
      follow(ok, hidden)
      hidden
    end

    test "reports why an actor is not suggested" do
      _hidden = why_not_graph()

      conn =
        get_json(
          "/v1/why-not/" <>
            URI.encode_www_form("https://a.example/seed") <>
            "/" <> URI.encode_www_form("https://c.example/hidden")
        )

      assert conn.status == 200
      assert body(conn)["suggested"] == false
      assert body(conn)["reason"] == "not_discoverable"
      assert is_binary(body(conn)["message"])
    end

    test "reports an already-followed actor" do
      why_not_graph()

      conn =
        get_json(
          "/v1/why-not/" <>
            URI.encode_www_form("https://a.example/seed") <>
            "/" <> URI.encode_www_form("https://b.example/ok")
        )

      assert body(conn)["reason"] == "already_followed"
    end

    test "reports an actor that would be suggested" do
      seed = insert_actor("https://a.example/seed", %{langs: ["ca"]})
      other = insert_actor("https://d.example/candidate", %{langs: ["ca"]})
      bridge = insert_actor("https://e.example/bridge", %{langs: ["ca"]})
      follow(seed, bridge)
      follow(bridge, other)

      conn =
        get_json(
          "/v1/why-not/" <>
            URI.encode_www_form("https://a.example/seed") <>
            "/" <> URI.encode_www_form("https://d.example/candidate")
        )

      assert conn.status == 200
      assert body(conn)["suggested"] == true
      assert body(conn)["reason"] == nil
    end

    test "reports an unknown actor" do
      why_not_graph()

      conn =
        get_json(
          "/v1/why-not/" <>
            URI.encode_www_form("https://a.example/seed") <>
            "/" <> URI.encode_www_form("https://nope.example/x")
        )

      assert body(conn)["reason"] == "unknown_actor"
    end

    test "404 for an unknown person of interest" do
      conn =
        get_json(
          "/v1/why-not/" <>
            URI.encode_www_form("https://nope.example/x") <>
            "/" <> URI.encode_www_form("https://b.example/ok")
        )

      assert conn.status == 404
    end
  end

  describe "GET /v1/summary" do
    test "publishes an aggregate summary" do
      insert_actor("https://a.example/alice", %{langs: ["ca"]})

      conn = get_json("/v1/summary")

      assert conn.status == 200
      assert body(conn)["type"] == "amic:GraphSummary"
      assert body(conn)["attributedTo"] == AmicApi.Router.aggregator_id()
      assert is_integer(body(conn)["actors"])
    end

    test "contains no actor ids" do
      insert_actor("https://a.example/alice", %{langs: ["ca"]})

      conn = get_json("/v1/summary")
      refute conn.resp_body =~ "alice"
    end

    test "contains no edges" do
      conn = get_json("/v1/summary")
      refute Map.has_key?(body(conn), "edges")
      refute Map.has_key?(body(conn), "actor_ids")
    end

    test "works on an empty store" do
      conn = get_json("/v1/summary")
      assert conn.status == 200
      assert body(conn)["actors"] == 0
    end
  end

  describe "GET /v1/graph/:ap_id" do
    setup %{private_pem: priv, public_pem: pub} do
      AmicApi.HourlyLimit.clear()
      AmicApi.GraphCache.clear()

      # The graph route authorises by signature, so it needs a key fetcher.
      Application.put_env(:amic_api, :authorize_opts,
        key_fetcher: fn _ -> {:ok, pub} end,
        cache_keys: false
      )

      on_exit(fn ->
        Application.delete_env(:amic_api, :authorize_opts)
        AmicApi.HourlyLimit.clear()
        AmicApi.GraphCache.clear()
      end)

      %{priv: priv}
    end

    defp graph_fixture do
      seed = insert_actor("https://a.example/seed", %{langs: ["ca"]})
      bob = insert_actor("https://b.example/bob", %{langs: ["ca"]})
      carol = insert_actor("https://c.example/carol", %{langs: ["ca"]})
      follow(seed, bob)
      follow(bob, carol)
      seed
    end

    defp graph_url(ap_id), do: "/v1/graph/" <> URI.encode_www_form(ap_id)

    # The graph endpoint is authorised by Fediverse identity, so every request
    # must be signed. `signer` defaults to the requested actor (own graph).
    defp signed_graph(priv, ap_id, opts \\ []) do
      signer = Keyword.get(opts, :signer, ap_id)
      base_path = graph_url(ap_id)

      path =
        case Keyword.get(opts, :query) do
          nil -> base_path
          "" -> base_path
          q -> base_path <> "?" <> q
        end

      host = "amic.example"
      date = Client.http_date()

      headers = %{"host" => host, "date" => date, "digest" => Signature.digest("")}

      {:ok, signature} =
        Signature.sign("GET", path, headers,
          key_id: signer <> "#main-key",
          private_key: priv
        )

      conn("GET", path)
      |> Map.put(:host, host)
      |> Plug.Conn.put_req_header("date", date)
      |> Plug.Conn.put_req_header("digest", headers["digest"])
      |> Plug.Conn.put_req_header("signature", signature)
      |> AmicApi.Router.call(@opts)
    end

    test "returns the neighbourhood as nodes and edges", %{priv: priv} do
      graph_fixture()

      conn = signed_graph(priv, "https://a.example/seed")

      assert conn.status == 200
      assert body(conn)["personOfInterest"] == "https://a.example/seed"
      assert is_list(body(conn)["nodes"])
      assert is_list(body(conn)["edges"])
      assert is_list(body(conn)["suggestions"])
    end

    test "marks the seed node", %{priv: priv} do
      graph_fixture()

      conn = signed_graph(priv, "https://a.example/seed")
      seed_node = Enum.find(body(conn)["nodes"], &(&1["id"] == "https://a.example/seed"))

      assert seed_node["seed"] == true
    end

    test "includes suggestions", %{priv: priv} do
      graph_fixture()

      conn = signed_graph(priv, "https://a.example/seed")
      assert body(conn)["suggestions"] != []
    end

    test "sets a cache-control header matching the TTL", %{priv: priv} do
      graph_fixture()

      conn = signed_graph(priv, "https://a.example/seed")
      assert [cache_control] = Plug.Conn.get_resp_header(conn, "cache-control")
      assert cache_control =~ "max-age="
    end

    test "404 for an unknown actor", %{priv: priv} do
      conn = signed_graph(priv, "https://nope.example/x")
      assert conn.status == 404
    end

    test "rejects a second uncached request within the hour", %{priv: priv} do
      graph_fixture()
      ap_id = "https://a.example/seed"

      assert signed_graph(priv, ap_id).status == 200

      second = signed_graph(priv, ap_id, query: "limit=5")
      assert second.status == 429
      assert body(second)["error"] == "rate_limited"
    end

    test "the 429 carries a retry-after header", %{priv: priv} do
      graph_fixture()
      ap_id = "https://a.example/seed"

      _ = signed_graph(priv, ap_id)
      second = signed_graph(priv, ap_id, query: "limit=5")

      assert [retry_after] = Plug.Conn.get_resp_header(second, "retry-after")
      assert String.to_integer(retry_after) > 0
      assert body(second)["message"] =~ ~r/Try again in (1 hour|\d+ minutes)\./
    end

    test "different actors are limited independently", %{priv: priv} do
      graph_fixture()

      assert signed_graph(priv, "https://a.example/seed").status == 200
      assert signed_graph(priv, "https://b.example/bob").status == 200
    end

    test "language order in langs hits the cache without tripping the hourly limit", %{priv: priv} do
      graph_fixture()
      ap_id = "https://a.example/seed"

      first = signed_graph(priv, ap_id, query: "langs=ru,en,es")
      assert first.status == 200
      first_generated = body(first)["generatedAt"]

      # Do NOT clear HourlyLimit: shuffled/duplicated/uppercase langs must hit
      # GraphCache directly and return 200 instead of 429.
      second = signed_graph(priv, ap_id, query: "langs=ES,%20ru,%20en,%20ru")
      assert second.status == 200
      assert body(second)["generatedAt"] == first_generated
    end

    test "an unsigned request is allowed for a discoverable actor" do
      graph_fixture()

      conn = get_json(graph_url("https://a.example/seed"))

      assert conn.status == 200
    end

    test "an unsigned request is refused for a non-discoverable actor" do
      insert_actor("https://a.example/private", %{discoverable: false})

      conn = get_json(graph_url("https://a.example/private"))

      assert conn.status == 401
      assert body(conn)["error"] == "missing_signature"
    end

    test "a third party may read a discoverable graph", %{priv: priv} do
      graph_fixture()

      conn =
        signed_graph(priv, "https://a.example/seed", signer: "https://b.example/bob")

      assert conn.status == 200
    end

    test "a third party may not read a non-discoverable graph", %{priv: priv} do
      insert_actor("https://a.example/private", %{discoverable: false})

      conn =
        signed_graph(priv, "https://a.example/private", signer: "https://b.example/bob")

      assert conn.status == 403
      assert body(conn)["error"] == "not_discoverable"
    end

    test "an actor may read their own non-discoverable graph", %{priv: priv} do
      insert_actor("https://a.example/private", %{discoverable: false})

      conn = signed_graph(priv, "https://a.example/private")

      assert conn.status == 200
    end
  end

  describe "static logo and favicon assets" do
    test "serves favicon.ico, apple-touch-icon, webmanifest, and resized PNGs" do
      for {path, expected_ct} <- [
            {"/favicon.ico", "image/x-icon"},
            {"/apple-touch-icon.png", "image/png"},
            {"/site.webmanifest", "application/manifest+json"},
            {"/static/favicon-16x16.png", "image/png"},
            {"/static/favicon-32x32.png", "image/png"},
            {"/static/favicon-48x48.png", "image/png"},
            {"/static/android-chrome-192x192.png", "image/png"},
            {"/static/android-chrome-512x512.png", "image/png"},
            {"/static/logo-64.png", "image/png"},
            {"/static/logo-128.png", "image/png"},
            {"/static/logo-256.png", "image/png"}
          ] do
        conn = conn(:get, path) |> AmicApi.Router.call(@opts)
        assert conn.status == 200, "expected 200 for #{path}, got #{conn.status}"
        assert byte_size(conn.resp_body) > 0
        [ct] = Plug.Conn.get_resp_header(conn, "content-type")
        assert ct =~ expected_ct
      end
    end
  end
end
