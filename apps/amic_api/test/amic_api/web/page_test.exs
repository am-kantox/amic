defmodule AmicApi.Web.PageTest do
  @moduledoc """
  Tests for the web GUI.

  The page is a single self-contained string, so these check the things that
  would break it in a browser rather than the visual design: it is well-formed
  enough to parse, it has no external dependencies, and it actually calls the
  endpoint it claims to.
  """
  use ExUnit.Case, async: true

  alias AmicApi.Web.Page

  describe "html/0" do
    test "is a complete document" do
      html = Page.html()

      assert String.starts_with?(html, "<!DOCTYPE html>")
      assert html =~ "<html"
      assert html =~ "</html>"
      assert html =~ "<head>"
      assert html =~ "<body>"
    end

    test "declares a viewport so it works on phones" do
      assert Page.html() =~ ~S(name="viewport")
    end

    test "has a title" do
      assert Page.html() =~ "<title>"
    end

    test "inlines its CSS and JS" do
      html = Page.html()

      assert html =~ "<style>"
      assert html =~ "<script>"
    end

    test "has no external dependencies" do
      html = Page.html()

      # No CDN links, no external scripts, no remote fonts: the page must work
      # offline and add no supply-chain surface.
      refute html =~ ~S(<script src=)
      refute html =~ ~S(<link rel="stylesheet")
      refute html =~ "cdn."
      refute html =~ "googleapis"
    end

    test "contains the request form" do
      html = Page.html()

      assert html =~ ~S(id="form")
      assert html =~ ~S(id="ap-id")
      assert html =~ ~S(id="submit")
    end

    test "calls the graph endpoint" do
      assert Page.html() =~ "/v1/graph/"
    end

    test "handles the hourly limit as a normal outcome" do
      html = Page.html()

      # A 429 is expected behaviour, not an error state.
      assert html =~ "429"
      assert html =~ "requested recently"
    end

    test "escapes user content before rendering" do
      # The renderer builds HTML from server data; unescaped ids would be an
      # injection vector.
      html = Page.html()
      assert html =~ "function esc"
      assert html =~ "function safeHref"
      refute html =~ "/^https?:///"
    end

    test "mentions the once-per-hour policy" do
      assert Page.html() =~ "once per hour"
    end

    test "exposes sign-in and Fediverse login directly from the home page" do
      html = Page.html()

      assert html =~ ~S(href="/login")
      assert html =~ ~S(href="/register")
      assert html =~ ~S(id="home-fedi-form")
      assert html =~ "/v1/auth/fediverse/start"
    end

    test "auto-fits and cools the SVG force-directed graph layout" do
      html = Page.html()

      assert html =~ "var tempStart"
      assert html =~ "var minX = Infinity"
      assert html =~ "var scale = Math.min"
      assert html =~ "--followed:"
      assert html =~ "Followed"
      assert html =~ ~S(<a class="node)
      assert html =~ ~S(<a class="graph-node")
      assert html =~ "Top 10%"
      assert html =~ "Next 20%"
      assert html =~ "Others"
      assert html =~ ~S(id="graph-zoom-in")
      assert html =~ ~S(id="graph-zoom-out")
      assert html =~ ~S(id="graph-zoom-reset")
      assert html =~ ~S(id="graph-zoom-pct")
      assert html =~ "function zoomAt"
      assert html =~ "addEventListener('wheel'"
    end

    test "includes favicon links, webmanifest, and header logo" do
      html = Page.html()

      assert html =~ ~S(href="/favicon.ico")
      assert html =~ ~S(href="/static/favicon-16x16.png")
      assert html =~ ~S(href="/static/favicon-32x32.png")
      assert html =~ ~S(href="/static/favicon-48x48.png")
      assert html =~ ~S(href="/apple-touch-icon.png")
      assert html =~ ~S(href="/site.webmanifest")
      assert html =~ ~S(src="/static/logo-64.png")
    end

    test "persists last person of interest in a cookie and defaults to signed-in user handle" do
      html = Page.html()

      assert html =~ "amic_last_poi"
      assert html =~ "setCookie('amic_last_poi'"
      assert html =~ "apInput.value = d.user.handle"
      assert html =~ ~S(id="refresh-crawl")
      assert html =~ "/v1/crawl"
      assert html =~ ~S(id="actor-card")
      assert html =~ "data-node-id="
      assert html =~ "showActorCard"
      assert html =~ "/v1/me/history?limit=8&unique=true"
    end
  end

  describe "design" do
    test "uses a dark theme with a CSS variable palette" do
      html = Page.html()

      assert html =~ "--bg:"
      assert html =~ "--accent:"
    end

    test "is responsive" do
      assert Page.html() =~ "@media"
    end

    test "uses a system font stack rather than a webfont" do
      assert Page.html() =~ "-apple-system"
    end
  end
end
