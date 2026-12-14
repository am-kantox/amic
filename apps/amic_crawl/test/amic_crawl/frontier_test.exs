defmodule AmicCrawl.FrontierTest do
  use ExUnit.Case, async: true

  alias AmicCrawl.Frontier

  describe "new/2 and pop/1" do
    test "yields the seed first at depth 0" do
      f = Frontier.new("https://a.example/users/alice")
      assert {:ok, "https://a.example/users/alice", 0, _} = Frontier.pop(f)
    end

    test "reports exhausted when empty" do
      f = Frontier.new("https://a.example/alice")
      {:ok, _, _, f} = Frontier.pop(f)
      assert Frontier.pop(f) == :exhausted
    end
  end

  describe "push/3" do
    test "enqueues at depth + 1" do
      f = Frontier.new("https://a.example/alice")
      {:ok, _, depth, f} = Frontier.pop(f)
      f = Frontier.push(f, ["https://b.example/bob"], depth)

      assert {:ok, "https://b.example/bob", 1, _} = Frontier.pop(f)
    end

    test "ignores URLs already visited" do
      f = Frontier.new("https://a.example/alice")
      {:ok, _, depth, f} = Frontier.pop(f)
      f = Frontier.push(f, ["https://a.example/alice"], depth)

      assert Frontier.pop(f) == :exhausted
    end

    test "ignores duplicates within one push" do
      f = Frontier.new("https://a.example/alice")
      {:ok, _, depth, f} = Frontier.pop(f)
      f = Frontier.push(f, ["https://b.example/bob", "https://b.example/bob"], depth)

      {:ok, _, _, f} = Frontier.pop(f)
      assert Frontier.pop(f) == :exhausted
    end

    test "respects max_depth" do
      f = Frontier.new("https://a.example/alice", max_depth: 1)
      {:ok, _, depth, f} = Frontier.pop(f)
      f = Frontier.push(f, ["https://b.example/bob"], depth)
      {:ok, _, depth, f} = Frontier.pop(f)
      f = Frontier.push(f, ["https://c.example/carol"], depth)

      assert Frontier.pop(f) == :exhausted
    end

    test "does not exhaust prematurely when pushed URLs exceed max_actors" do
      f = Frontier.new("https://a.example/alice", max_actors: 3)
      {:ok, "https://a.example/alice", depth, f} = Frontier.pop(f)

      # Pushing 10 neighbours should not stop the crawl after 1 actor; max_actors
      # caps popped actors (3 total), not discovered URLs.
      urls = for i <- 1..10, do: "https://h#{i}.example/u#{i}"
      f = Frontier.push(f, urls, depth)

      assert {:ok, _, 1, f} = Frontier.pop(f)
      assert {:ok, _, 1, f} = Frontier.pop(f)
      assert :exhausted = Frontier.pop(f)
    end

    test "ignores non-binary entries" do
      f = Frontier.new("https://a.example/alice")
      {:ok, _, depth, f} = Frontier.pop(f)
      f = Frontier.push(f, [nil, "https://b.example/bob"], depth)

      {:ok, url, _, _} = Frontier.pop(f)
      assert url == "https://b.example/bob"
    end
  end

  describe "per-host budget" do
    test "skips hosts that hit their request ceiling" do
      f = Frontier.new("https://a.example/alice", max_requests_per_host: 1)
      {:ok, "https://a.example/alice", depth, f} = Frontier.pop(f)

      # a.example is now at its ceiling; b.example is fresh.
      f = Frontier.push(f, ["https://a.example/bob", "https://b.example/carol"], depth)

      assert {:ok, "https://b.example/carol", _, _} = Frontier.pop(f)
    end

    test "tracks per-host request counts" do
      f = Frontier.new("https://a.example/alice")
      {:ok, _, _, f} = Frontier.pop(f)
      assert Frontier.host_counts(f) == %{"a.example" => 1}
    end
  end

  describe "visited_count/1" do
    test "counts the seed" do
      assert Frontier.visited_count(Frontier.new("https://a.example/alice")) == 1
    end
  end

  describe "host_of/1" do
    test "extracts the host" do
      assert Frontier.host_of("https://mastodon.example/users/alice") == "mastodon.example"
    end

    test "falls back for unparseable URLs" do
      assert Frontier.host_of("not a url") == "unknown"
    end
  end
end
