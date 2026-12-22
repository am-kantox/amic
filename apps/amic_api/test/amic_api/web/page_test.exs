defmodule AmicApi.Web.PageTest do
  @moduledoc """
  Tests for the web GUI.

  The page is a single self-contained string, so these check the things that
  would break it in a browser rather than the visual design: it is well-formed
  enough to parse, it has no external dependencies, and it actually calls the
  endpoint it claims to.
  """
  use ExUnit.Case, async: true

  alias AmicApi.Web.{Page, Pages}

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
      assert html =~ ~S(<span class="node)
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

    test "shows the graph before the ranked suggestions and the actor pills" do
      html = Page.html()

      # The graph is the thing being asked for; the ranked list and the actor
      # pills are readings of it, so they come after it.
      graph_pos = index_of(html, "<h2>Graph</h2>")
      sugg_pos = index_of(html, "Top ' + suggestions.length + ' suggestions")
      actors_pos = index_of(html, "Actors in the neighbourhood")

      assert graph_pos > 0
      assert sugg_pos > graph_pos
      assert actors_pos > sugg_pos
    end

    test "suggestion cards carry the author's content summary" do
      html = Page.html()

      # The same text the graph's hover card shows: a handle alone does not
      # tell you whether you want to follow someone.
      assert html =~ ~S(class="summary")
      assert html =~ "s.summary"
      assert html =~ "inclination"
    end

    test "offers a per-actor approve toggle for signed-in users" do
      html = Page.html()

      assert html =~ "data-approve="
      assert html =~ "approveButton"
      assert html =~ "aria-pressed"
      assert html =~ "/v1/me/approved"
      assert html =~ "toggleApproved"
      # A signed-out visitor gets no button rather than one that always fails.
      assert html =~ "if (!authCsrf) { return ''; }"
    end

    test "keeps a local approved-suggestions list with JSON export" do
      html = Page.html()

      assert html =~ "approved-box"
      assert html =~ "renderApprovedBox"
      assert html =~ "amic-approved-suggestions/1"
      assert html =~ "amic-approved-suggestions.json"
      assert html =~ "approved-export"
      assert html =~ "approved-clear"
      assert html =~ "function exportApproved"
    end

    test "shows approved-suggestion notes on the graph page" do
      html = Page.html()

      # The note is the user's own reminder, so it is shown inline rather than
      # hidden behind a hover.
      assert html =~ "node-note"
      assert html =~ "it.note"
    end

    test "the account page can edit the approved list by hand" do
      html = Pages.account_html()

      # Add an actor manually, with an optional note.
      assert html =~ ~S(id="approved-add-form")
      assert html =~ ~S(id="approved-add-actor")
      assert html =~ ~S(id="approved-add-note")

      # Per-item note editing, saved to the note endpoint.
      assert html =~ "note-input"
      assert html =~ "save-note-btn"
      assert html =~ "/v1/me/approved/note"
      assert html =~ "data-note-for="
      assert html =~ "maxlength=\"2000\""
    end

    defp index_of(html, needle) do
      case :binary.match(html, needle) do
        {pos, _} -> pos
        :nomatch -> -1
      end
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
