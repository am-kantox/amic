defmodule AmicApi.Web.DocsTest do
  @moduledoc """
  Tests for the server-rendered documentation pages and their routes.
  """
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias AmicApi.Router
  alias AmicApi.Web.{Docs, Page, Pages}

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

  describe "all documentation pages" do
    @doc_routes [
      {"/docs", :overview_html, "What is Amic?"},
      {"/docs/gui", :gui_html, "Using the Web GUI"},
      {"/docs/http-api", :http_api_html, "HTTP API Reference"},
      {"/docs/activitypub", :activitypub_html, "FEP-7e9f &amp; ActivityPub"},
      {"/docs/fediverse-guide", :fediverse_guide_html,
       "For Fediverse Users &amp; Instance Admins"}
    ]

    for {path, fun, heading} <- @doc_routes do
      test "GET #{path} returns 200 HTML with complete self-contained document" do
        conn =
          :get
          |> conn(unquote(path))
          |> Router.call(@router_opts)

        assert conn.status == 200
        assert get_resp_header(conn, "content-type") |> List.first() =~ "text/html"

        html = conn.resp_body
        assert String.starts_with?(html, "<!DOCTYPE html>")
        assert html =~ "<h1>#{unquote(heading)}</h1>"
        assert html =~ ~S(name="viewport")

        assert html =~
                 ~S(<meta property="og:url" content="https://amic.oeditus.com) <>
                   unquote(path) <> ~S(")

        assert html =~ "<style>"
        assert html =~ "<script>"

        # Self-contained: no external scripts, stylesheets, or CDNs
        refute html =~ ~S(<script src=)
        refute html =~ ~S(<link rel="stylesheet")
        refute html =~ "cdn."
        refute html =~ "googleapis"
      end

      test "Docs.#{fun}/0 includes sidebar links to all doc sections" do
        html = apply(Docs, unquote(fun), [])

        assert html =~ ~S(href="/docs")
        assert html =~ ~S(href="/docs/gui")
        assert html =~ ~S(href="/docs/http-api")
        assert html =~ ~S(href="/docs/activitypub")
        assert html =~ ~S(href="/docs/fediverse-guide")
      end
    end
  end

  describe "content coverage" do
    test "overview explains Amic and uses the configured origin and WebFinger handle" do
      html = Docs.overview_html()

      assert html =~ "Catalan"
      assert html =~ "FEP-7e9f"
      assert html =~ "https://amic.oeditus.com/actor"
      assert html =~ "acct:amic@amic.oeditus.com"
      assert html =~ "3 suggestions per instance"
    end

    test "GUI guide covers graph, hover cards, Fediverse OAuth, local accounts, and admin" do
      html = Docs.gui_html()

      assert html =~ "once per hour"
      assert html =~ "Queue fresh crawl"
      assert html =~ "Top 10%"
      assert html =~ "Next 20%"
      assert html =~ "discoverable: false"
      assert html =~ "/account"
      assert html =~ "/admin"
    end

    test "HTTP API guide covers all primary endpoints with configured origin" do
      html = Docs.http_api_html()

      assert html =~ "https://amic.oeditus.com/v1/suggestions"
      assert html =~ "GET /v1/graph/:ap_id"
      assert html =~ "POST /v1/bridges"
      assert html =~ "POST /v1/reciprocal"
      assert html =~ "GET /v1/why-not/:ap_id/:actor"
      assert html =~ "POST /v1/optout"
      assert html =~ "/v1/crawl"
      assert html =~ "/v1/budgets"
      assert html =~ "/v1/summary"
      assert html =~ "Retry-After"
    end

    test "ActivityPub guide covers FEP-7e9f inbox delivery, JSON-LD types, and HTTP Signatures" do
      html = Docs.activitypub_html()

      assert html =~ "https://w3id.org/fep/7e9f#"
      assert html =~ "amic:Aggregator"
      assert html =~ "amic:SuggestionRequest"
      assert html =~ "amic:SuggestionCollection"
      assert html =~ "amic:OptOut"
      assert html =~ "https://amic.oeditus.com/actor/inbox"
      assert html =~ "(request-target) host date digest"
      assert html =~ "rsa-sha256"
    end

    test "Fediverse guide covers user opt-out and admin politeness, User-Agent, budgets, and robots.txt" do
      html = Docs.fediverse_guide_html()

      assert html =~ "amic:OptOut"
      assert html =~ "amic:optedOut"
      assert html =~ "discoverable: false"
      assert html =~ "Amic/0.1"
      assert html =~ "500 requests/day/host"
      assert html =~ "User-agent: amic"
      assert html =~ "Crawl-delay"
      assert html =~ "https://amic.oeditus.com/v1/budgets/mastodon.example"
      assert html =~ "Authorised Fetch"
    end
  end

  describe "navigation links across existing pages" do
    test "home page and shared shell pages link to /docs" do
      assert Page.html() =~ ~S(<a href="/docs">Docs</a>)
      assert Pages.login_html() =~ ~S(<a href="/docs">Docs</a>)
      assert Pages.register_html() =~ ~S(<a href="/docs">Docs</a>)
      assert Pages.account_html() =~ ~S(<a href="/docs">Docs</a>)
      assert Pages.admin_html() =~ ~S(<a href="/docs">Docs</a>)
    end
  end
end
