defmodule AmicApi.FediverseOAuthTest do
  use AmicStore.DataCase, async: false

  import Plug.Test
  import Plug.Conn

  alias AmicApi.{FediverseOAuth, Router}
  alias AmicApi.Worker.SyncSelfImport
  alias AmicStore.{Accounts, Actor, ActorTopic, Crypto, Follow, LocalUser, Repo}

  @opts Router.init([])

  setup_all do
    %{keypair: Crypto.generate_rsa_keypair()}
  end

  setup do
    AmicApi.GraphCache.clear()
    AmicApi.HourlyLimit.clear()

    on_exit(fn ->
      Application.delete_env(:amic_api, :fediverse_oauth_http_client)
    end)

    :ok
  end

  describe "extract_host/1" do
    test "extracts host from handles, URLs, and bare domains" do
      assert {:ok, "mastodon.social"} = FediverseOAuth.extract_host("mastodon.social")
      assert {:ok, "mastodon.social"} = FediverseOAuth.extract_host("@mudasobwa@mastodon.social")
      assert {:ok, "mastodon.social"} = FediverseOAuth.extract_host("mudasobwa@MASTODON.SOCIAL")

      assert {:ok, "mastodon.social"} =
               FediverseOAuth.extract_host("https://mastodon.social/@mudasobwa")

      assert {:ok, "mastodon.social"} =
               FediverseOAuth.extract_host("https://fosstodon.org/@mudasobwa@mastodon.social")
    end

    test "blocks SSRF targets and invalid hosts" do
      for bad <- ["localhost", "127.0.0.1", "169.254.169.254", "internal.local", "notahost", ""] do
        assert {:error, :invalid_instance} = FediverseOAuth.extract_host(bad)
      end
    end
  end

  describe "end-to-end transparent Fediverse OAuth2 login" do
    test "registers app once, logs in transparently, reuses account on repeat login, and prevents state replay",
         %{keypair: kp} do
      parent = self()

      fake_http = fn
        :post, "https://mastodon.social/api/v1/apps", body, _headers ->
          send(parent, {:app_registered, body})
          {:ok, %{"client_id" => "cid-123", "client_secret" => "csec-xyz"}}

        :post, "https://mastodon.social/oauth/token", body, _headers ->
          assert body["client_id"] == "cid-123"
          assert body["client_secret"] == "csec-xyz"
          assert body["code"] == "auth-code-1"
          {:ok, %{"access_token" => "tok-abc"}}

        :get, "https://mastodon.social/api/v1/accounts/verify_credentials", nil, headers ->
          assert {"authorization", "Bearer tok-abc"} in headers

          {:ok,
           %{
             "id" => "42",
             "username" => "mudasobwa",
             "display_name" => "Aleksei",
             "url" => "https://mastodon.social/@mudasobwa",
             "note" => "<p>Elixir &amp; Fediverse</p>",
             "discoverable" => false
           }}

        :get, "https://mastodon.social/api/v1/accounts/42/following?limit=80", nil, _headers ->
          {:ok,
           [
             %{"id" => "101", "username" => "kev", "url" => "https://fosstodon.org/@kev"}
           ]}

        :get,
        "https://mastodon.social/api/v1/accounts/42/statuses?limit=40&exclude_reblogs=true",
        nil,
        _headers ->
          {:ok,
           [
             %{
               "id" => "s1",
               "uri" => "https://mastodon.social/users/mudasobwa/statuses/s1",
               "visibility" => "public",
               "content" => "<p>Building Elixir OTP and #kubernetes clusters today!</p>",
               "created_at" => "2026-12-17T10:00:00Z"
             },
             %{
               "id" => "s2",
               "uri" => "https://mastodon.social/users/mudasobwa/statuses/s2",
               "visibility" => "private",
               "content" => "<p>Followers-only secret #privatepost</p>",
               "created_at" => "2026-12-17T11:00:00Z"
             }
           ]}
      end

      Application.put_env(:amic_api, :fediverse_oauth_http_client, fake_http)

      # 1. Start OAuth flow from a handle.
      start_res =
        conn(
          "POST",
          "/v1/auth/fediverse/start",
          Jason.encode!(%{"instance" => "@mudasobwa@mastodon.social"})
        )
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)

      assert start_res.status == 200
      %{"authorize_url" => auth_url} = Jason.decode!(start_res.resp_body)

      assert_received {:app_registered, %{"scopes" => "read:accounts read:follows read:statuses"}}

      uri = URI.parse(auth_url)
      assert uri.host == "mastodon.social"
      assert uri.path == "/oauth/authorize"
      q = URI.decode_query(uri.query)
      assert q["client_id"] == "cid-123"
      assert q["scope"] == "read:accounts read:follows read:statuses"
      state = q["state"]

      # 2. Callback completes login, creates local user transparently, and sets session cookie.
      cb_res =
        Router.call(
          conn(
            "GET",
            "/v1/auth/fediverse/callback?code=auth-code-1&state=#{URI.encode_www_form(state)}"
          ),
          @opts
        )

      assert cb_res.status == 302
      assert get_resp_header(cb_res, "location") == ["/account"]
      cookie = cb_res.resp_cookies["amic_session"].value
      assert is_binary(cookie)

      # /v1/me reflects the federated identity.
      me_res =
        conn("GET", "/v1/me")
        |> put_req_header("cookie", "amic_session=#{cookie}")
        |> Router.call(@opts)

      assert me_res.status == 200
      me = Jason.decode!(me_res.resp_body)
      assert me["authenticated"] == true
      assert me["user"]["auth_provider"] == "fediverse"
      assert me["user"]["external_handle"] == "@mudasobwa@mastodon.social"
      assert me["user"]["external_ap_id"] == "https://mastodon.social/users/mudasobwa"
      first_user_id = me["user"]["id"]

      # Self-import persisted the actor (discoverable: false), their follow, and
      # their public-only toot content profile (excluding followers-only posts).
      actor = Repo.get_by!(Actor, ap_id: "https://mastodon.social/users/mudasobwa")
      assert actor.discoverable == false
      kev = Repo.get_by!(Actor, ap_id: "https://fosstodon.org/users/kev")
      assert Repo.get_by(Follow, follower_id: actor.id, followee_id: kev.id) != nil

      topics = for t <- Repo.all(ActorTopic), t.actor_id == actor.id, do: t.topic

      assert "elixir" in topics
      assert "#kubernetes" in topics
      refute "#privatepost" in topics

      # Logged-in owner can view their own non-discoverable graph via cookie session.
      own_graph =
        conn("GET", "/v1/graph/" <> URI.encode_www_form("https://mastodon.social/@mudasobwa"))
        |> put_req_header("cookie", "amic_session=#{cookie}")
        |> Router.call(@opts)

      assert own_graph.status == 200

      # Unauthenticated caller is still refused with 401 on the non-discoverable actor.
      anon_graph =
        Router.call(
          conn("GET", "/v1/graph/" <> URI.encode_www_form("https://mastodon.social/@mudasobwa")),
          @opts
        )

      assert anon_graph.status == 401

      # 3. Replaying the same state fails cleanly (redirects to /login?error=...).
      replay =
        Router.call(
          conn(
            "GET",
            "/v1/auth/fediverse/callback?code=auth-code-1&state=#{URI.encode_www_form(state)}"
          ),
          @opts
        )

      assert replay.status == 302
      assert hd(get_resp_header(replay, "location")) =~ "/login?error="

      # 4. Second login on the same instance reuses cached OAuth app (no second /api/v1/apps call)
      #    and logs into the same user record.
      start2 =
        conn(
          "POST",
          "/v1/auth/fediverse/start",
          Jason.encode!(%{"instance" => "mastodon.social"})
        )
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)

      assert start2.status == 200
      refute_received {:app_registered, _}

      state2 =
        start2.resp_body
        |> Jason.decode!()
        |> Map.fetch!("authorize_url")
        |> URI.parse()
        |> Map.fetch!(:query)
        |> URI.decode_query()
        |> Map.fetch!("state")

      cb2 =
        Router.call(
          conn(
            "GET",
            "/v1/auth/fediverse/callback?code=auth-code-1&state=#{URI.encode_www_form(state2)}"
          ),
          @opts
        )

      assert cb2.status == 302
      cookie2 = cb2.resp_cookies["amic_session"].value

      me2 =
        conn("GET", "/v1/me")
        |> put_req_header("cookie", "amic_session=#{cookie2}")
        |> Router.call(@opts)
        |> Map.fetch!(:resp_body)
        |> Jason.decode!()

      assert me2["user"]["id"] == first_user_id

      # 5. Username collision with an existing local user picks a disambiguated local username.
      {:ok, _existing} =
        Accounts.create_admin("alice", "existingpassword123", keypair: kp)

      {:ok, fed_alice} =
        Accounts.find_or_create_federated_user(
          %{
            external_ap_id: "https://fosstodon.org/users/alice",
            host: "fosstodon.org",
            username: "alice",
            display_name: "Alice Remote"
          },
          keypair: kp
        )

      assert fed_alice.username != "alice"
      assert fed_alice.username =~ "alice"
      assert fed_alice.external_handle == "@alice@fosstodon.org"
    end

    test "grants admin privileges when handle matches AMIC_ADMIN_HANDLES", %{keypair: kp} do
      Application.put_env(:amic_store, :admin_handles, ["mudasobwa@mastodon.social"])
      on_exit(fn -> Application.delete_env(:amic_store, :admin_handles) end)

      {:ok, admin_user} =
        Accounts.find_or_create_federated_user(
          %{
            external_ap_id: "https://mastodon.social/users/mudasobwa",
            host: "mastodon.social",
            username: "mudasobwa",
            display_name: "Aleksei"
          },
          keypair: kp
        )

      assert admin_user.role == "admin"
      assert Accounts.admin?(admin_user)

      {:ok, raw_token, _session} = Accounts.create_session(admin_user)

      overview =
        conn("GET", "/v1/admin/overview")
        |> put_req_header("cookie", "amic_session=#{raw_token}")
        |> Router.call(@opts)

      assert overview.status == 200
    end

    test "live self-import supports on-demand sync, daily worker, revocation cleanup, and user disable",
         %{keypair: kp} do
      {:ok, user} =
        Accounts.find_or_create_federated_user(
          %{
            external_ap_id: "https://mastodon.social/users/syncuser",
            host: "mastodon.social",
            username: "syncuser",
            display_name: "Sync User"
          },
          keypair: kp
        )

      {:ok, user} = Accounts.enable_self_import(user, "live-token-1")
      assert user.self_import_enabled == true
      assert {:ok, "live-token-1"} = Accounts.decrypt_oauth_token(user)

      # User is due for daily sync (last_self_import_at is nil).
      assert Enum.any?(Accounts.list_due_self_import_users(), &(&1.id == user.id))

      fake_http = fn
        :get, "https://mastodon.social/api/v1/accounts/verify_credentials", nil, _headers ->
          {:ok,
           %{
             "id" => "99",
             "username" => "syncuser",
             "display_name" => "Sync User",
             "url" => "https://mastodon.social/@syncuser"
           }}

        :get, "https://mastodon.social/api/v1/accounts/99/following?limit=80", nil, _headers ->
          {:ok,
           [%{"id" => "5", "username" => "friend", "url" => "https://fosstodon.org/@friend"}]}

        :get,
        "https://mastodon.social/api/v1/accounts/99/statuses?limit=40&exclude_reblogs=true",
        nil,
        _headers ->
          {:ok,
           [
             %{
               "id" => "st1",
               "uri" => "https://mastodon.social/users/syncuser/statuses/st1",
               "visibility" => "public",
               "content" => "<p>Daily #rustlang and #fediverse update</p>",
               "created_at" => "2026-12-17T12:00:00Z"
             }
           ]}
      end

      Application.put_env(:amic_api, :fediverse_oauth_http_client, fake_http)

      # Worker per-user sync succeeds and stamps last_self_import_at.
      parent = self()

      assert {:ok, _} =
               FediverseOAuth.sync_user(user,
                 enqueue: fn url ->
                   send(parent, {:first_circle_queued, url})
                   {:queued, url}
                 end
               )

      assert_received {:first_circle_queued, "https://fosstodon.org/users/friend"}

      synced_actor = Repo.get_by!(Actor, ap_id: "https://mastodon.social/users/syncuser")
      assert synced_actor.follows_crawled_at != nil

      assert :ok = SyncSelfImport.perform(%Oban.Job{args: %{"user_id" => user.id}})
      reloaded = Repo.get!(LocalUser, user.id)
      assert reloaded.last_self_import_at != nil
      refute Enum.any?(Accounts.list_due_self_import_users(), &(&1.id == user.id))

      # On-demand POST /v1/me/sync and DELETE /v1/me/sync work with CSRF.
      {:ok, token, session} = Accounts.create_session(reloaded)

      sync_res =
        conn("POST", "/v1/me/sync")
        |> put_req_header("cookie", "amic_session=#{token}")
        |> put_req_header("x-csrf-token", session.csrf_token)
        |> Router.call(@opts)

      assert sync_res.status == 200
      assert Jason.decode!(sync_res.resp_body)["user"]["self_import_enabled"] == true

      # Revoked remote token (401) wipes token and disables live sync automatically.
      Application.put_env(:amic_api, :fediverse_oauth_http_client, fn :get, _, _, _ ->
        {:error, {:http_status, 401}}
      end)

      assert :ok = SyncSelfImport.perform(%Oban.Job{args: %{"user_id" => user.id}})
      revoked = Repo.get!(LocalUser, user.id)
      assert revoked.self_import_enabled == false
      assert revoked.encrypted_oauth_token == nil
      assert revoked.last_self_import_error == "token_revoked"

      # Re-enable and verify DELETE /v1/me/sync disables & wipes token cleanly.
      {:ok, _} = Accounts.enable_self_import(revoked, "live-token-2")

      del_res =
        conn("DELETE", "/v1/me/sync")
        |> put_req_header("cookie", "amic_session=#{token}")
        |> put_req_header("x-csrf-token", session.csrf_token)
        |> Router.call(@opts)

      assert del_res.status == 200
      disabled = Repo.get!(LocalUser, user.id)
      assert disabled.self_import_enabled == false
      assert disabled.encrypted_oauth_token == nil
    end
  end
end
