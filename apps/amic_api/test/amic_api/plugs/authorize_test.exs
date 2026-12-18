defmodule AmicApi.Plugs.AuthorizeTest do
  @moduledoc """
  Tests for Fediverse-identity authorization.

  Amic keeps no accounts: an actor's instance vouches for them by publishing
  their key, so a client that can sign with that key has proven it controls the
  actor. This plug turns that proof into a permission.
  """
  use AmicStore.DataCase, async: false

  import Plug.Test

  alias AmicActivitypub.{Client, Signature}
  alias AmicApi.KeyCache
  alias AmicApi.Plugs.Authorize
  alias AmicStore.{Actor, Repo}

  @open "https://a.example/open"
  @closed "https://a.example/closed"

  setup_all do
    {private_pem, public_pem} = Signature.generate_keypair()
    %{private_pem: private_pem, public_pem: public_pem}
  end

  setup %{public_pem: public_pem} do
    KeyCache.clear()

    {:ok, _} =
      Repo.insert(
        Actor.changeset(%Actor{}, %{ap_id: @open, host: "a.example", discoverable: true})
      )

    {:ok, _} =
      Repo.insert(
        Actor.changeset(%Actor{}, %{ap_id: @closed, host: "a.example", discoverable: false})
      )

    Application.put_env(:amic_api, :authorize_opts,
      key_fetcher: fn _ -> {:ok, public_pem} end,
      cache_keys: false
    )

    on_exit(fn ->
      Application.delete_env(:amic_api, :authorize_opts)
      KeyCache.clear()
    end)

    :ok
  end

  describe "authorize/2 policy" do
    test "an actor may always see their own graph" do
      assert :ok = Authorize.authorize(@open, @open)
      assert :ok = Authorize.authorize(@closed, @closed)
    end

    test "anyone may see a discoverable actor's graph" do
      assert :ok = Authorize.authorize("https://b.example/someone", @open)
    end

    test "only the actor may see a non-discoverable graph" do
      assert {:error, :not_discoverable} =
               Authorize.authorize("https://b.example/someone", @closed)
    end

    test "an unknown actor is a 404, not a 403" do
      assert {:error, :unknown_actor} =
               Authorize.authorize("https://b.example/someone", "https://nope.example/x")
    end

    test "an unsigned request is allowed for a discoverable actor" do
      assert :ok = Authorize.authorize(nil, @open)
    end

    test "an unsigned request is refused for a non-discoverable actor" do
      assert {:error, :missing_signature} = Authorize.authorize(nil, @closed)
    end
  end

  describe "call/2 with a signature" do
    defp signed_conn(private_pem, actor, opts \\ []) do
      path = "/v1/graph/" <> URI.encode_www_form(actor)
      host = "amic.example"
      date = Client.http_date()

      headers = %{"host" => host, "date" => date, "digest" => Signature.digest("")}

      {:ok, signature} =
        Signature.sign("GET", path, headers,
          key_id: Keyword.get(opts, :key_id, actor <> "#main-key"),
          private_key: private_pem
        )

      conn("GET", path)
      |> Map.merge(%{host: host, path_params: %{"ap_id" => URI.encode_www_form(actor)}})
      |> Plug.Conn.put_req_header("date", date)
      |> Plug.Conn.put_req_header("digest", headers["digest"])
      |> Plug.Conn.put_req_header("signature", signature)
    end

    test "allows an actor to fetch their own graph", %{private_pem: priv} do
      conn =
        Authorize.call(
          signed_conn(priv, @closed),
          Authorize.init(
            key_fetcher: Application.get_env(:amic_api, :authorize_opts)[:key_fetcher],
            cache_keys: false
          )
        )

      refute conn.halted
      assert conn.assigns.authorized_actor == @closed
    end

    test "allows a third party to fetch a discoverable graph", %{private_pem: priv} do
      conn =
        Authorize.call(
          signed_conn(priv, @open, key_id: "https://b.example/someone#main-key"),
          Authorize.init(
            key_fetcher: Application.get_env(:amic_api, :authorize_opts)[:key_fetcher],
            cache_keys: false
          )
        )

      refute conn.halted
    end

    test "refuses a third party fetching a private graph", %{private_pem: priv} do
      conn =
        Authorize.call(
          signed_conn(priv, @closed, key_id: "https://b.example/someone#main-key"),
          Authorize.init(
            key_fetcher: Application.get_env(:amic_api, :authorize_opts)[:key_fetcher],
            cache_keys: false
          )
        )

      assert conn.halted
      assert conn.status == 403
      assert Jason.decode!(conn.resp_body)["error"] == "not_discoverable"
    end

    test "allows an unsigned request for a discoverable actor", %{public_pem: pub} do
      conn =
        conn("GET", "/v1/graph/x")
        |> Map.put(:path_params, %{"ap_id" => URI.encode_www_form(@open)})
        |> Authorize.call(Authorize.init(key_fetcher: fn _ -> {:ok, pub} end, cache_keys: false))

      refute conn.halted
      assert conn.assigns.authorized_actor == @open
    end

    test "canonicalizes /@user and @user@host to the indexed ap_id", %{public_pem: pub} do
      {:ok, _} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://mastodon.social/users/mudasobwa",
            host: "mastodon.social",
            preferred_username: "mudasobwa",
            discoverable: true
          })
        )

      for form <- [
            "https://mastodon.social/@mudasobwa",
            "https://mastodon.social/users/mudasobwa/",
            "@mudasobwa@mastodon.social"
          ] do
        conn =
          conn("GET", "/v1/graph/x")
          |> Map.put(:path_params, %{"ap_id" => URI.encode_www_form(form)})
          |> Authorize.call(
            Authorize.init(key_fetcher: fn _ -> {:ok, pub} end, cache_keys: false)
          )

        refute conn.halted
        assert conn.assigns.authorized_actor == "https://mastodon.social/users/mudasobwa"
      end
    end

    test "refuses an unsigned request for a non-discoverable actor", %{public_pem: pub} do
      conn =
        conn("GET", "/v1/graph/x")
        |> Map.put(:path_params, %{"ap_id" => URI.encode_www_form(@closed)})
        |> Authorize.call(Authorize.init(key_fetcher: fn _ -> {:ok, pub} end, cache_keys: false))

      assert conn.halted
      assert conn.status == 401
      assert Jason.decode!(conn.resp_body)["error"] == "missing_signature"
    end

    test "an unknown actor is a 404 for a third party", %{private_pem: priv} do
      # Asking for your *own* unknown graph passes authorization — you may always
      # see yourself — and the 404 comes later from the graph load. A third party
      # asking for an unknown actor is refused here.
      conn =
        Authorize.call(
          signed_conn(priv, "https://nope.example/x",
            key_id: "https://b.example/someone#main-key"
          ),
          Authorize.init(
            key_fetcher: Application.get_env(:amic_api, :authorize_opts)[:key_fetcher],
            cache_keys: false
          )
        )

      assert conn.halted
      assert conn.status == 404
      assert Jason.decode!(conn.resp_body)["error"] == "not_found"
    end
  end
end
