defmodule AmicApi.AutoCrawlTest do
  use AmicStore.DataCase, async: false

  alias AmicApi.AutoCrawl
  alias AmicStore.{CrawlBudget, OptOut}

  describe "maybe_enqueue/2" do
    test "enqueues a CrawlActor job for a valid HTTPS actor URL when enabled" do
      parent = self()

      inserter = fn changeset ->
        send(parent, {:enqueued, changeset})
        {:ok, changeset}
      end

      assert {:queued, "https://mastodon.social/users/alice"} =
               AutoCrawl.maybe_enqueue("https://mastodon.social/users/alice",
                 enabled: true,
                 inserter: inserter
               )

      assert_received {:enqueued, changeset}
      assert changeset.changes.args["url"] == "https://mastodon.social/users/alice"
      assert changeset.changes.args["max_depth"] == 2
      assert changeset.changes.args["max_actors"] == 100
      assert changeset.changes.queue == "crawl_default"
    end

    test "skips when disabled" do
      assert :skipped =
               AutoCrawl.maybe_enqueue("https://mastodon.social/users/alice",
                 enabled: false,
                 inserter: fn _ -> flunk("should not enqueue") end
               )
    end

    test "skips private/loopback/non-https URLs (SSRF guard)" do
      for bad <- [
            "http://mastodon.social/users/alice",
            "https://127.0.0.1/users/alice",
            "https://localhost/users/alice",
            "https://169.254.169.254/latest/meta-data",
            "not-a-url"
          ] do
        assert :skipped =
                 AutoCrawl.maybe_enqueue(bad,
                   enabled: true,
                   inserter: fn _ -> flunk("should not enqueue #{bad}") end
                 )
      end
    end

    test "skips actors in the opt-out registry" do
      ap_id = "https://mastodon.social/users/optedout"
      :ok = OptOut.register(ap_id)

      assert :skipped =
               AutoCrawl.maybe_enqueue(ap_id,
                 enabled: true,
                 inserter: fn _ -> flunk("should not enqueue opted-out actor") end
               )
    end

    test "skips hosts whose daily budget is already exhausted" do
      host = "exhausted.example"
      :ok = CrawlBudget.consume(host, limit: 1)

      Application.put_env(:amic_crawl, :host_daily_limits, %{host => 1})
      on_exit(fn -> Application.put_env(:amic_crawl, :host_daily_limits, %{}) end)

      assert :skipped =
               AutoCrawl.maybe_enqueue("https://#{host}/users/alice",
                 enabled: true,
                 inserter: fn _ -> flunk("should not enqueue exhausted host") end
               )
    end
  end
end
