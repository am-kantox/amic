defmodule AmicApi.FediverseOAuthTest do
  use AmicStore.DataCase, async: false

  import Plug.Test
  import Plug.Conn

  alias AmicApi.{FediverseOAuth, Router}
  alias AmicStore.{Accounts, Crypto}

  @opts Router.init([])

  setup_all do
    %{keypair: Crypto.generate_rsa_keypair()}
  end

  setup do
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
             "username" => "mudasobwa",
             "display_name" => "Aleksei",
             "url" => "https://mastodon.social/@mudasobwa",
             "note" => "<p>Elixir &amp; Fediverse</p>"
           }}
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
      assert_received {:app_registered, %{"scopes" => "read:accounts"}}

      uri = URI.parse(auth_url)
      assert uri.host == "mastodon.social"
      assert uri.path == "/oauth/authorize"
      q = URI.decode_query(uri.query)
      assert q["client_id"] == "cid-123"
      assert q["scope"] == "read:accounts"
      state = q["state"]

      # 2. Callback completes login, creates local user transparently, and sets session cookie.
      cb_res =
        conn(
          "GET",
          "/v1/auth/fediverse/callback?code=auth-code-1&state=#{URI.encode_www_form(state)}"
        )
        |> Router.call(@opts)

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

      # 3. Replaying the same state fails cleanly (redirects to /login?error=...).
      replay =
        conn(
          "GET",
          "/v1/auth/fediverse/callback?code=auth-code-1&state=#{URI.encode_www_form(state)}"
        )
        |> Router.call(@opts)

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
        conn(
          "GET",
          "/v1/auth/fediverse/callback?code=auth-code-1&state=#{URI.encode_www_form(state2)}"
        )
        |> Router.call(@opts)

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
  end
end
