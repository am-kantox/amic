defmodule AmicApi.DiscoveryTest do
  @moduledoc """
  Tests for NodeInfo 2.1 (`/.well-known/nodeinfo`, `/nodeinfo/2.1`) and
  FEP-844e capability discovery (`generator.implements`) on `/actor` and
  local `Person` actors.
  """
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias AmicApi.{Discovery, Router, UserFederation}
  alias AmicStore.LocalUser

  @router_opts Router.init([])

  setup do
    original = Application.get_env(:amic_api, :aggregator_id)
    Application.put_env(:amic_api, :aggregator_id, "https://amic.oeditus.com/actor")

    on_exit(fn ->
      case original do
        nil -> Application.delete_env(:amic_api, :aggregator_id)
        val -> Application.put_env(:amic_api, :aggregator_id, val)
      end
    end)

    :ok
  end

  describe "NodeInfo 2.1 (FEP-f1d5)" do
    test "GET /.well-known/nodeinfo advertises the 2.1 schema link" do
      conn =
        :get
        |> conn("/.well-known/nodeinfo")
        |> Router.call(@router_opts)

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> List.first() =~ "application/json"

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

    test "GET /nodeinfo/2.1 returns a valid NodeInfo 2.1 document with Amic metadata" do
      conn =
        :get
        |> conn("/nodeinfo/2.1")
        |> Router.call(@router_opts)

      assert conn.status == 200

      content_type = get_resp_header(conn, "content-type") |> List.first()
      assert content_type =~ "application/json"
      assert content_type =~ ~s(profile="http://nodeinfo.diaspora.software/ns/schema/2.1#")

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
  end

  describe "FEP-844e capability discovery" do
    test "GET /actor includes FEP-844e @context term and generator.implements" do
      conn =
        :get
        |> conn("/actor")
        |> Router.call(@router_opts)

      assert conn.status == 200
      doc = Jason.decode!(conn.resp_body)

      assert Discovery.fep_844e_context() in doc["@context"]
      assert_implements_capabilities(doc["generator"])
    end

    test "UserFederation.actor_document/1 includes FEP-844e @context term and generator.implements" do
      user = %LocalUser{
        username: "alice",
        display_name: "Alice",
        bio: "Hello",
        discoverable: true,
        public_key_pem: "-----BEGIN PUBLIC KEY-----\nTEST\n-----END PUBLIC KEY-----\n"
      }

      doc = UserFederation.actor_document(user)

      assert Discovery.fep_844e_context() in doc["@context"]
      assert_implements_capabilities(doc["generator"])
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
