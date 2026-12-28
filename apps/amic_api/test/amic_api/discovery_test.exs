defmodule AmicApi.DiscoveryTest do
  @moduledoc """
  Tests for NodeInfo 2.1 (`/.well-known/nodeinfo`, `/nodeinfo/2.1`) and
  FEP-844e capability discovery (`generator.implements`) on `/actor` and
  local `Person` actors, including login gating and DoS throttling.
  """
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias AmicApi.{Discovery, Router, Throttle, UserFederation}
  alias AmicApi.Plugs.Session
  alias AmicStore.{Accounts, LocalUser, Repo}
  alias Ecto.Adapters.SQL.Sandbox

  @router_opts Router.init([])

  setup do
    :ok = Sandbox.checkout(Repo)
    Sandbox.mode(Repo, {:shared, self()})

    original_agg = Application.get_env(:amic_api, :aggregator_id)
    original_limits = Application.get_env(:amic_api, :throttle_limits)
    Application.put_env(:amic_api, :aggregator_id, "https://amic.oeditus.com/actor")
    Throttle.clear()

    on_exit(fn ->
      Throttle.clear()

      case original_agg do
        nil -> Application.delete_env(:amic_api, :aggregator_id)
        val -> Application.put_env(:amic_api, :aggregator_id, val)
      end

      case original_limits do
        nil -> Application.delete_env(:amic_api, :throttle_limits)
        val -> Application.put_env(:amic_api, :throttle_limits, val)
      end
    end)

    :ok
  end

  defp create_signed_in_user(username \\ "discoverer") do
    {:ok, user} = Accounts.create_admin(username, "a-very-strong-password-123")
    {:ok, raw_token, _session} = Accounts.create_session(user)
    {user, raw_token}
  end

  defp with_session(conn, raw_token) do
    put_req_cookie(conn, Session.cookie_name(), raw_token)
  end

  describe "NodeInfo 2.1 (FEP-f1d5)" do
    test "GET /.well-known/nodeinfo requires login" do
      conn =
        :get
        |> conn("/.well-known/nodeinfo")
        |> Router.call(@router_opts)

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body)["error"] == "unauthorized"
    end

    test "GET /nodeinfo/2.1 requires login" do
      conn =
        :get
        |> conn("/nodeinfo/2.1")
        |> Router.call(@router_opts)

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body)["error"] == "unauthorized"
    end

    test "GET /.well-known/nodeinfo advertises the 2.1 schema link when signed in" do
      {_user, token} = create_signed_in_user()

      conn =
        :get
        |> conn("/.well-known/nodeinfo")
        |> with_session(token)
        |> Router.call(@router_opts)

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> List.first() =~ "application/json"
      assert get_resp_header(conn, "cache-control") == ["private, max-age=300"]
      assert get_resp_header(conn, "vary") == ["cookie"]
      assert get_resp_header(conn, "x-ratelimit-limit") != []

      body = Jason.decode!(conn.resp_body)

      assert body == %{
               "links" => [
                 %{
                   "rel" => "http://nodeinfo.diaspora.software/ns/schema/2.1",
                   "href" => "https://amic.oeditus.com/nodeinfo/2.1"
                 }
               ]
             }
    end

    test "GET /nodeinfo/2.1 returns a valid NodeInfo 2.1 document when signed in" do
      {_user, token} = create_signed_in_user()

      conn =
        :get
        |> conn("/nodeinfo/2.1")
        |> with_session(token)
        |> Router.call(@router_opts)

      assert conn.status == 200

      content_type = get_resp_header(conn, "content-type") |> List.first()
      assert content_type =~ "application/json"
      assert content_type =~ ~s(profile="http://nodeinfo.diaspora.software/ns/schema/2.1#")
      assert get_resp_header(conn, "cache-control") == ["private, max-age=300"]
      assert get_resp_header(conn, "vary") == ["cookie"]

      doc = Jason.decode!(conn.resp_body)
      assert doc["version"] == "2.1"
      assert doc["software"]["name"] == "amic"
      assert is_binary(doc["software"]["version"])
      assert doc["software"]["repository"] == "https://codeberg.org/amic/amic"
      assert doc["protocols"] == ["activitypub"]
      assert doc["services"] == %{"inbound" => [], "outbound" => []}
      assert doc["openRegistrations"] == false

      assert is_integer(doc["usage"]["users"]["total"])
      assert is_integer(doc["usage"]["localPosts"])

      meta = doc["metadata"]
      assert meta["aggregator"] == "https://amic.oeditus.com/actor"
      assert meta["queryEndpoint"] == "https://amic.oeditus.com/v1/suggestions"
      assert meta["openapi"] == "https://amic.oeditus.com/openapi.json"
      assert meta["swagger"] == "https://amic.oeditus.com/swagger"
      assert "https://w3id.org/fep/7e9f" in meta["fep"]
      assert "https://w3id.org/fep/844e" in meta["fep"]
      assert "https://w3id.org/fep/f1d5" in meta["fep"]
      assert meta["vocabularyRevision"] == 1
    end

    test "NodeInfo endpoints throttle authenticated callers with 429 and Retry-After" do
      Application.put_env(:amic_api, :throttle_limits, %{nodeinfo: {2, 60}})
      {_user, token} = create_signed_in_user()

      assert conn(:get, "/.well-known/nodeinfo")
             |> with_session(token)
             |> Router.call(@router_opts)
             |> Map.get(:status) == 200

      assert conn(:get, "/nodeinfo/2.1")
             |> with_session(token)
             |> Router.call(@router_opts)
             |> Map.get(:status) == 200

      limited =
        :get
        |> conn("/nodeinfo/2.1")
        |> with_session(token)
        |> Router.call(@router_opts)

      assert limited.status == 429
      assert get_resp_header(limited, "retry-after") != []
      assert Jason.decode!(limited.resp_body)["error"] == "rate_limited"
    end

    test "NodeInfo endpoints throttle unauthenticated floods with 429" do
      Application.put_env(:amic_api, :throttle_limits, %{nodeinfo: {2, 60}})

      assert conn(:get, "/nodeinfo/2.1") |> Router.call(@router_opts) |> Map.get(:status) == 401
      assert conn(:get, "/nodeinfo/2.1") |> Router.call(@router_opts) |> Map.get(:status) == 401

      limited = conn(:get, "/nodeinfo/2.1") |> Router.call(@router_opts)
      assert limited.status == 429
      assert get_resp_header(limited, "retry-after") != []
    end
  end

  describe "FEP-844e capability discovery" do
    test "GET /actor omits FEP-844e when unauthenticated" do
      conn =
        :get
        |> conn("/actor")
        |> Router.call(@router_opts)

      assert conn.status == 200
      doc = Jason.decode!(conn.resp_body)

      refute Discovery.fep_844e_context() in doc["@context"]
      refute Map.has_key?(doc, "generator")
    end

    test "GET /actor includes FEP-844e @context term and generator.implements when signed in" do
      {_user, token} = create_signed_in_user()

      conn =
        :get
        |> conn("/actor")
        |> with_session(token)
        |> Router.call(@router_opts)

      assert conn.status == 200
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
      assert get_resp_header(conn, "vary") == ["cookie"]
      doc = Jason.decode!(conn.resp_body)

      assert Discovery.fep_844e_context() in doc["@context"]
      assert_implements_capabilities(doc["generator"])
    end

    test "GET /users/:username includes FEP-844e only when signed in" do
      {user, token} = create_signed_in_user("alice")

      anon =
        :get
        |> conn("/users/#{user.username}")
        |> put_req_header("accept", "application/activity+json")
        |> Router.call(@router_opts)

      assert anon.status == 200
      anon_doc = Jason.decode!(anon.resp_body)
      refute Discovery.fep_844e_context() in anon_doc["@context"]
      refute Map.has_key?(anon_doc, "generator")

      authed =
        :get
        |> conn("/users/#{user.username}")
        |> put_req_header("accept", "application/activity+json")
        |> with_session(token)
        |> Router.call(@router_opts)

      assert authed.status == 200
      assert get_resp_header(authed, "cache-control") == ["private, no-store"]
      authed_doc = Jason.decode!(authed.resp_body)
      assert Discovery.fep_844e_context() in authed_doc["@context"]
      assert_implements_capabilities(authed_doc["generator"])
    end

    test "UserFederation.actor_document/2 omits FEP-844e by default and includes it on opt-in" do
      user = %LocalUser{
        username: "alice",
        display_name: "Alice",
        bio: "Hello",
        discoverable: true,
        public_key_pem: "-----BEGIN PUBLIC KEY-----\nTEST\n-----END PUBLIC KEY-----\n"
      }

      default_doc = UserFederation.actor_document(user)
      refute Discovery.fep_844e_context() in default_doc["@context"]
      refute Map.has_key?(default_doc, "generator")

      fep_doc = UserFederation.actor_document(user, include_fep_844e: true)
      assert Discovery.fep_844e_context() in fep_doc["@context"]
      assert_implements_capabilities(fep_doc["generator"])
    end

    test "FEP-844e actor endpoints throttle authenticated and unauthenticated floods with 429" do
      Application.put_env(:amic_api, :throttle_limits, %{fep_844e: {2, 60}})
      {user, token} = create_signed_in_user("bob")

      # Authenticated requests hit limit after 2
      assert conn(:get, "/actor")
             |> with_session(token)
             |> Router.call(@router_opts)
             |> Map.get(:status) == 200

      assert conn(:get, "/users/#{user.username}")
             |> put_req_header("accept", "application/activity+json")
             |> with_session(token)
             |> Router.call(@router_opts)
             |> Map.get(:status) == 200

      limited = conn(:get, "/actor") |> with_session(token) |> Router.call(@router_opts)
      assert limited.status == 429
      assert get_resp_header(limited, "retry-after") != []
      assert Jason.decode!(limited.resp_body)["error"] == "rate_limited"

      # Unauthenticated flood from IP also hits limit after 2
      assert conn(:get, "/actor") |> Router.call(@router_opts) |> Map.get(:status) == 200
      assert conn(:get, "/actor") |> Router.call(@router_opts) |> Map.get(:status) == 200

      anon_limited = conn(:get, "/actor") |> Router.call(@router_opts)
      assert anon_limited.status == 429
      assert get_resp_header(anon_limited, "retry-after") != []
    end
  end

  defp assert_implements_capabilities(generator) do
    assert generator["type"] == "Application"
    assert generator["name"] == "Amic"
    assert is_list(generator["implements"])

    hrefs = Enum.map(generator["implements"], & &1["href"])
    assert "https://w3id.org/fep/7e9f" in hrefs
    assert "https://w3id.org/fep/844e" in hrefs
    assert "https://w3id.org/fep/f1d5" in hrefs
    assert "https://datatracker.ietf.org/doc/html/draft-cavage-http-signatures-12" in hrefs
  end
end
