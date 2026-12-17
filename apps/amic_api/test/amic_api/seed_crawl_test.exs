defmodule AmicApi.SeedCrawlTest do
  use AmicStore.DataCase, async: false

  import Plug.Test
  import Plug.Conn

  alias AmicApi.{Router, SeedCrawl}
  alias AmicStore.{Accounts, Crypto, OptOut}

  @opts Router.init([])

  setup_all do
    %{keypair: Crypto.generate_rsa_keypair()}
  end

  setup do
    on_exit(fn -> Application.delete_env(:amic_api, :seed_crawl_opts) end)
    :ok
  end

  describe "parse_list/1" do
    test "parses newlines, commas, ignores blanks and # comments, and deduplicates" do
      raw = """
      # Elixir folks
      @alice@mastodon.social
      https://fosstodon.org/@kev, https://lemmy.world/u/bob

      @alice@mastodon.social
      """

      assert SeedCrawl.parse_list(raw) == [
               "@alice@mastodon.social",
               "https://fosstodon.org/@kev",
               "https://lemmy.world/u/bob"
             ]
    end
  end

  describe "enqueue_all/2" do
    test "normalizes and enqueues valid entries while skipping SSRF, invalid, and opted-out actors" do
      :ok = OptOut.register("https://mastodon.social/users/optedout")

      parent = self()

      inserter = fn changeset ->
        send(parent, {:enqueued, changeset.changes.args})
        {:ok, changeset}
      end

      raw = """
      @alice@mastodon.social
      https://fosstodon.org/@kev/
      !elixir@lemmy.world
      https://mastodon.social/@optedout
      http://127.0.0.1/users/evil
      not-a-valid-actor
      """

      summary = SeedCrawl.enqueue_all(raw, max_depth: 3, max_actors: 200, inserter: inserter)

      assert summary.total == 6

      assert summary.queued == [
               "https://mastodon.social/@alice",
               "https://fosstodon.org/@kev",
               "https://lemmy.world/c/elixir"
             ]

      assert summary.skipped == [
               "https://mastodon.social/@optedout",
               "http://127.0.0.1/users/evil",
               "not-a-valid-actor"
             ]

      assert_received {:enqueued,
                       %{
                         "url" => "https://mastodon.social/@alice",
                         "max_depth" => 3,
                         "max_actors" => 200
                       }}

      assert_received {:enqueued, %{"url" => "https://fosstodon.org/@kev"}}
      assert_received {:enqueued, %{"url" => "https://lemmy.world/c/elixir"}}
    end
  end

  describe "POST /v1/admin/crawl/seeds" do
    test "requires admin auth + CSRF and queues valid seeds", %{keypair: kp} do
      {:ok, _admin} = Accounts.create_admin("operator", "adminpassword123", keypair: kp)

      Application.put_env(:amic_api, :seed_crawl_opts, inserter: fn cs -> {:ok, cs} end)

      # Unauthenticated -> 401
      unauth =
        conn(
          :post,
          "/v1/admin/crawl/seeds",
          Jason.encode!(%{"seeds" => "@alice@mastodon.social"})
        )
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)

      assert unauth.status == 401

      # Sign in as admin
      login =
        conn(
          :post,
          "/v1/auth/login",
          Jason.encode!(%{"username" => "operator", "password" => "adminpassword123"})
        )
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)

      cookie = login.resp_cookies["amic_session"].value
      csrf = Jason.decode!(login.resp_body)["csrf_token"]

      res =
        conn(
          :post,
          "/v1/admin/crawl/seeds",
          Jason.encode!(%{
            "seeds" => "@alice@mastodon.social\nhttps://localhost/bad",
            "max_depth" => 2,
            "max_actors" => 50
          })
        )
        |> put_req_header("content-type", "application/json")
        |> put_req_header("cookie", "amic_session=#{cookie}")
        |> put_req_header("x-csrf-token", csrf)
        |> Router.call(@opts)

      assert res.status == 202
      body = Jason.decode!(res.resp_body)
      assert body["queued_count"] == 1
      assert body["skipped_count"] == 1
      assert body["queued"] == ["https://mastodon.social/@alice"]
      assert body["skipped"] == ["https://localhost/bad"]
    end
  end

  describe "POST /v1/crawl" do
    test "queues an explicit crawl and returns 202" do
      parent = self()

      Application.put_env(:amic_api, :crawl_request_opts,
        inserter: fn cs ->
          send(parent, {:explicit_crawl, cs.changes.args})
          {:ok, cs}
        end
      )

      on_exit(fn -> Application.delete_env(:amic_api, :crawl_request_opts) end)

      res =
        conn(:post, "/v1/crawl", Jason.encode!(%{"actor" => "@mudasobwa@mastodon.social"}))
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)

      assert res.status == 202
      body = Jason.decode!(res.resp_body)
      assert body["status"] == "crawl_queued"
      assert body["actor"] == "https://mastodon.social/@mudasobwa"
      assert_received {:explicit_crawl, %{"url" => "https://mastodon.social/@mudasobwa"}}

      bad =
        conn(:post, "/v1/crawl", Jason.encode!(%{"actor" => "http://127.0.0.1/users/evil"}))
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)

      assert bad.status == 422
    end
  end
end
