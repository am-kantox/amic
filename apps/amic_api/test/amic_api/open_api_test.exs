defmodule AmicApi.OpenApiTest do
  @moduledoc """
  Tests for the OpenAPI 3.0.3 specification, `/openapi.json`, `/swagger`,
  static `docs/openapi.json` parity, login gating, and DoS throttling.
  """
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias AmicApi.{OpenApi, Router, Throttle}
  alias AmicApi.Plugs.Session
  alias AmicStore.{Accounts, Repo}
  alias Ecto.Adapters.SQL.Sandbox

  @router_opts Router.init([])

  setup do
    :ok = Sandbox.checkout(Repo)
    Sandbox.mode(Repo, {:shared, self()})

    original = Application.get_env(:amic_api, :aggregator_id)
    original_limits = Application.get_env(:amic_api, :throttle_limits)
    Application.put_env(:amic_api, :aggregator_id, "https://amic.oeditus.com/actor")
    Throttle.clear()

    on_exit(fn ->
      Throttle.clear()

      case original do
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

  defp sign_in_cookie do
    {:ok, user} = Accounts.create_admin("specviewer", "a-very-strong-password-123")
    {:ok, raw_token, _session} = Accounts.create_session(user)
    raw_token
  end

  defp with_session(conn, raw_token) do
    put_req_cookie(conn, Session.cookie_name(), raw_token)
  end

  describe "GET /openapi.json" do
    test "requires login and returns 401 when unauthenticated" do
      conn =
        :get
        |> conn("/openapi.json")
        |> Router.call(@router_opts)

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body)["error"] == "unauthorized"
    end

    test "returns a valid OpenAPI 3.0.3 JSON document when signed in" do
      token = sign_in_cookie()

      conn =
        :get
        |> conn("/openapi.json")
        |> with_session(token)
        |> Router.call(@router_opts)

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> List.first() =~ "application/json"
      assert get_resp_header(conn, "access-control-allow-origin") == []
      assert get_resp_header(conn, "cache-control") == ["private, max-age=300"]
      assert get_resp_header(conn, "vary") == ["cookie"]
      assert get_resp_header(conn, "x-ratelimit-limit") != []

      spec = Jason.decode!(conn.resp_body)
      assert spec["openapi"] == "3.0.3"
      assert spec["info"]["title"] =~ "Amic"

      assert spec["servers"] == [
               %{"url" => "https://amic.oeditus.com", "description" => "This Amic node"}
             ]

      schemes = Map.keys(spec["components"]["securitySchemes"])
      assert "HttpSignature" in schemes
      assert "SessionCookie" in schemes
      assert "CsrfToken" in schemes
    end

    test "throttles authenticated and unauthenticated floods with 429 and Retry-After" do
      Application.put_env(:amic_api, :throttle_limits, %{openapi: {2, 60}})
      token = sign_in_cookie()

      assert conn(:get, "/openapi.json")
             |> with_session(token)
             |> Router.call(@router_opts)
             |> Map.get(:status) == 200

      assert conn(:get, "/openapi.json")
             |> with_session(token)
             |> Router.call(@router_opts)
             |> Map.get(:status) == 200

      limited =
        :get
        |> conn("/openapi.json")
        |> with_session(token)
        |> Router.call(@router_opts)

      assert limited.status == 429
      assert get_resp_header(limited, "retry-after") != []
      assert Jason.decode!(limited.resp_body)["error"] == "rate_limited"

      # Unauthenticated flood from IP is also throttled
      assert conn(:get, "/openapi.json") |> Router.call(@router_opts) |> Map.get(:status) == 401
      assert conn(:get, "/openapi.json") |> Router.call(@router_opts) |> Map.get(:status) == 401

      anon_limited = conn(:get, "/openapi.json") |> Router.call(@router_opts)
      assert anon_limited.status == 429
      assert get_resp_header(anon_limited, "retry-after") != []
    end

    test "every operation has unique operationId, tags, summary, and responses" do
      spec = OpenApi.spec()
      tag_names = MapSet.new(spec["tags"], & &1["name"])

      op_ids =
        for {path, methods} <- spec["paths"],
            {method, op} <- methods do
          assert is_binary(op["operationId"]) and op["operationId"] != "",
                 "missing operationId for #{method} #{path}"

          assert is_binary(op["summary"]) and op["summary"] != "",
                 "missing summary for #{method} #{path}"

          assert is_map(op["responses"]) and map_size(op["responses"]) > 0,
                 "missing responses for #{method} #{path}"

          assert is_list(op["tags"]) and op["tags"] != [],
                 "missing tags for #{method} #{path}"

          for tag <- op["tags"] do
            assert MapSet.member?(tag_names, tag),
                   "undeclared tag #{inspect(tag)} on #{method} #{path}"
          end

          op["operationId"]
        end

      assert length(op_ids) == length(Enum.uniq(op_ids))
    end

    test "every internal $ref resolves to an existing component" do
      spec = OpenApi.spec()
      refs = collect_refs(spec)
      assert refs != []

      for ref <- refs do
        assert String.starts_with?(ref, "#/"), "unexpected non-local ref: #{ref}"
        path = ref |> String.trim_leading("#/") |> String.split("/")
        assert get_in(spec, path) != nil, "broken $ref: #{ref}"
      end
    end

    test "documents all core HTTP and ActivityPub endpoints" do
      paths = Map.keys(OpenApi.spec()["paths"])

      for expected <- [
            "/health",
            "/ready",
            "/openapi.json",
            "/actor",
            "/.well-known/webfinger",
            "/.well-known/nodeinfo",
            "/nodeinfo/2.1",
            "/actor/inbox",
            "/inbox",
            "/v1/suggestions",
            "/v1/bridges",
            "/v1/reciprocal",
            "/v1/why-not/{ap_id}/{actor}",
            "/v1/search",
            "/v1/graph/{ap_id}",
            "/v1/optout",
            "/v1/optout/{ap_id}",
            "/v1/crawl",
            "/v1/budgets",
            "/v1/budgets/{host}",
            "/v1/summary",
            "/v1/auth/register",
            "/v1/auth/login",
            "/v1/auth/logout",
            "/v1/auth/fediverse/start",
            "/v1/auth/fediverse/callback",
            "/v1/me",
            "/v1/me/history",
            "/v1/me/approved",
            "/v1/me/approved/note",
            "/v1/me/approved/import",
            "/v1/me/follow",
            "/v1/me/notes",
            "/v1/me/sync",
            "/users/{username}",
            "/users/{username}/inbox",
            "/v1/admin/overview",
            "/v1/admin/invites",
            "/v1/admin/crawl/seeds"
          ] do
        assert expected in paths, "missing documented path: #{expected}"
      end
    end
  end

  describe "GET /swagger and /docs/swagger" do
    for path <- ["/swagger", "/docs/swagger"] do
      test "GET #{path} redirects unauthenticated visitors to /login" do
        conn =
          :get
          |> conn(unquote(path))
          |> Router.call(@router_opts)

        assert conn.status == 302
        expected = "/login?return_to=" <> URI.encode_www_form(unquote(path))
        assert get_resp_header(conn, "location") == [expected]
      end

      test "GET #{path} returns self-contained HTML explorer with no external CDNs when signed in" do
        token = sign_in_cookie()

        conn =
          :get
          |> conn(unquote(path))
          |> with_session(token)
          |> Router.call(@router_opts)

        assert conn.status == 200
        assert get_resp_header(conn, "content-type") |> List.first() =~ "text/html"
        assert get_resp_header(conn, "cache-control") == ["private, no-store"]
        assert get_resp_header(conn, "vary") == ["cookie"]
        assert String.starts_with?(conn.resp_body, "<!DOCTYPE html>")
        assert conn.resp_body =~ "/openapi.json"
        assert conn.resp_body =~ "Try it out"
        refute conn.resp_body =~ ~S(<script src=)
        refute conn.resp_body =~ "cdn."
      end
    end

    test "GET /swagger is throttled with 429 when limit is exceeded" do
      Application.put_env(:amic_api, :throttle_limits, %{openapi: {1, 60}})
      token = sign_in_cookie()

      assert conn(:get, "/swagger")
             |> with_session(token)
             |> Router.call(@router_opts)
             |> Map.get(:status) == 200

      limited =
        :get
        |> conn("/swagger")
        |> with_session(token)
        |> Router.call(@router_opts)

      assert limited.status == 429
      assert get_resp_header(limited, "retry-after") != []
    end
  end

  describe "static docs/openapi.json" do
    test "matches AmicApi.OpenApi.spec(origin: \"https://amic.example\")" do
      static_path = Path.expand("../../../../docs/openapi.json", __DIR__)
      assert File.exists?(static_path)

      static_spec = static_path |> File.read!() |> Jason.decode!()
      live_spec = OpenApi.spec(origin: "https://amic.example")

      assert static_spec == live_spec
    end
  end

  defp collect_refs(%{"$ref" => ref} = map) when is_binary(ref) do
    [ref | map |> Map.delete("$ref") |> Map.values() |> Enum.flat_map(&collect_refs/1)]
  end

  defp collect_refs(map) when is_map(map) do
    map |> Map.values() |> Enum.flat_map(&collect_refs/1)
  end

  defp collect_refs(list) when is_list(list) do
    Enum.flat_map(list, &collect_refs/1)
  end

  defp collect_refs(_), do: []
end
