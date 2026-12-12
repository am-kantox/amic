defmodule AmicCrawl.RobotsTest do
  use ExUnit.Case, async: true

  alias AmicCrawl.Robots

  describe "parse/1" do
    test "parses a single group" do
      parsed =
        Robots.parse("""
        User-agent: *
        Disallow: /private
        """)

      assert [%{agents: ["*"], rules: [%{allow: false, path: "/private"}]}] = parsed.groups
    end

    test "parses Allow and Disallow" do
      parsed =
        Robots.parse("""
        User-agent: *
        Disallow: /a
        Allow: /b
        """)

      [group] = parsed.groups
      assert length(group.rules) == 2
    end

    test "groups consecutive user-agents before any rule" do
      parsed =
        Robots.parse("""
        User-agent: alpha
        User-agent: beta
        Disallow: /x
        """)

      assert [%{agents: ["alpha", "beta"]}] = parsed.groups
    end

    test "starts a new group when a user-agent follows a rule" do
      parsed =
        Robots.parse("""
        User-agent: alpha
        Disallow: /x
        User-agent: beta
        Disallow: /y
        """)

      assert length(parsed.groups) == 2
    end

    test "parses Crawl-delay" do
      parsed =
        Robots.parse("""
        User-agent: *
        Crawl-delay: 5
        """)

      assert [%{crawl_delay: 5.0}] = parsed.groups
    end

    test "ignores comments" do
      parsed =
        Robots.parse("""
        # a comment
        User-agent: * # trailing
        Disallow: /x
        """)

      assert [%{agents: ["*"], rules: [%{path: "/x"}]}] = parsed.groups
    end

    test "ignores blank lines and malformed lines" do
      parsed =
        Robots.parse("""
        this line is nonsense
        User-agent: *
        Disallow: /x
        """)

      assert length(parsed.groups) == 1
    end

    test "handles an empty body" do
      assert Robots.parse("") == %{groups: []}
    end

    test "handles non-binary input" do
      assert Robots.parse(nil) == %{groups: []}
    end

    test "lowercases user agents" do
      parsed =
        Robots.parse("""
        User-agent: Amic
        Disallow: /x
        """)

      assert [%{agents: ["amic"]}] = parsed.groups
    end
  end

  describe "allowed?/3" do
    test "allows everything when there are no rules" do
      assert Robots.allowed?(Robots.parse(""), "amic", "/anything")
    end

    test "disallows a matching path" do
      parsed = Robots.parse("User-agent: *\nDisallow: /private")
      refute Robots.allowed?(parsed, "amic", "/private")
    end

    test "allows a non-matching path" do
      parsed = Robots.parse("User-agent: *\nDisallow: /private")
      assert Robots.allowed?(parsed, "amic", "/public")
    end

    test "longest match wins between Disallow and Allow" do
      parsed =
        Robots.parse("""
        User-agent: *
        Disallow: /private
        Allow: /private/public
        """)

      refute Robots.allowed?(parsed, "amic", "/private/secret")
      assert Robots.allowed?(parsed, "amic", "/private/public/page")
    end

    test "Allow wins a tie" do
      parsed =
        Robots.parse("""
        User-agent: *
        Disallow: /same
        Allow: /same
        """)

      assert Robots.allowed?(parsed, "amic", "/same")
    end

    test "a specific group overrides the wildcard group" do
      parsed =
        Robots.parse("""
        User-agent: *
        Disallow: /

        User-agent: amic
        Disallow: /private
        """)

      assert Robots.allowed?(parsed, "amic", "/public")
      refute Robots.allowed?(parsed, "amic", "/private")
    end

    test "an unrelated group does not apply" do
      parsed =
        Robots.parse("""
        User-agent: otherbot
        Disallow: /
        """)

      assert Robots.allowed?(parsed, "amic", "/anything")
    end

    test "supports the * wildcard" do
      parsed = Robots.parse("User-agent: *\nDisallow: /*.json$")
      refute Robots.allowed?(parsed, "amic", "/data.json")
      assert Robots.allowed?(parsed, "amic", "/data.json.txt")
    end

    test "supports the $ anchor" do
      parsed = Robots.parse("User-agent: *\nDisallow: /exact$")
      refute Robots.allowed?(parsed, "amic", "/exact")
      assert Robots.allowed?(parsed, "amic", "/exact/more")
    end

    test "an empty Disallow path is ignored" do
      parsed = Robots.parse("User-agent: *\nDisallow:")
      assert Robots.allowed?(parsed, "amic", "/anything")
    end
  end

  describe "crawl_delay/2" do
    test "returns the declared delay" do
      parsed = Robots.parse("User-agent: *\nCrawl-delay: 3")
      assert Robots.crawl_delay(parsed, "amic") == 3.0
    end

    test "returns nil when none is declared" do
      parsed = Robots.parse("User-agent: *\nDisallow: /x")
      assert Robots.crawl_delay(parsed, "amic") == nil
    end

    test "clamps an absurd delay" do
      parsed = Robots.parse("User-agent: *\nCrawl-delay: 99999")
      assert Robots.crawl_delay(parsed, "amic") == 60.0
    end

    test "returns nil for an unrelated group" do
      parsed = Robots.parse("User-agent: otherbot\nCrawl-delay: 5")
      assert Robots.crawl_delay(parsed, "amic") == nil
    end
  end

  describe "path_matches?/2" do
    test "matches a prefix" do
      assert Robots.path_matches?("/a", "/a/b")
    end

    test "does not match a different prefix" do
      refute Robots.path_matches?("/a", "/b")
    end

    test "supports the wildcard" do
      assert Robots.path_matches?("/a/*/c", "/a/b/c")
    end

    test "supports the anchor" do
      assert Robots.path_matches?("/a$", "/a")
      refute Robots.path_matches?("/a$", "/a/b")
    end
  end

  describe "url_for/1" do
    test "builds the robots.txt URL" do
      assert Robots.url_for("mastodon.example") == "https://mastodon.example/robots.txt"
    end
  end

  describe "check/2" do
    setup do
      AmicCrawl.RobotsCache.clear()
      on_exit(&AmicCrawl.RobotsCache.clear/0)
      :ok
    end

    test "allows when robots.txt is absent (404)" do
      client = fn _url -> {:ok, ""} end

      assert {:ok, %{allowed: true}} =
               Robots.check("https://a.example/users/alice", http_client: client)
    end

    test "denies when the server errors" do
      client = fn _url -> {:error, {:http_status, 500}} end

      assert {:error, {:http_status, 500}} =
               Robots.check("https://a.example/users/alice", http_client: client)
    end

    test "denies a disallowed path" do
      client = fn _url -> {:ok, "User-agent: *\nDisallow: /users"} end

      assert {:ok, %{allowed: false}} =
               Robots.check("https://a.example/users/alice", http_client: client)
    end

    test "reports the crawl delay" do
      client = fn _url -> {:ok, "User-agent: *\nCrawl-delay: 2"} end

      assert {:ok, %{crawl_delay: 2.0}} =
               Robots.check("https://a.example/users/alice", http_client: client)
    end

    test "rejects a URL with no host" do
      assert {:error, :no_host} = Robots.check("not a url", http_client: fn _ -> {:ok, ""} end)
    end
  end
end
