defmodule AmicApi.Plugs.VerifySignatureTest do
  @moduledoc """
  Tests for inbound HTTP Signature verification.

  These prove the cryptographic layer independently of the inbox policy: a
  request must fail if unsigned, if the signature is wrong, or if the key cannot
  be fetched.
  """
  use ExUnit.Case, async: true

  import Plug.Test

  alias AmicActivitypub.{Client, Signature}
  alias AmicApi.Plugs.VerifySignature

  @key_id "https://a.example/alice#main-key"
  @actor "https://a.example/alice"

  setup_all do
    {private_pem, public_pem} = Signature.generate_keypair()
    %{private_pem: private_pem, public_pem: public_pem}
  end

  # Each test must start from a cold cache: a key cached by an earlier test
  # would let a "wrong key" case pass verification, which is exactly the
  # staleness risk the cache has to avoid.
  setup do
    AmicApi.KeyCache.clear()
    on_exit(&AmicApi.KeyCache.clear/0)
    :ok
  end

  defp signed_conn(private_pem, opts \\ []) do
    body = Keyword.get(opts, :body, ~s({"type":"Follow"}))
    path = Keyword.get(opts, :path, "/inbox")
    method = Keyword.get(opts, :method, "POST")
    key_id = Keyword.get(opts, :key_id, @key_id)
    host = "amic.example"
    date = Keyword.get_lazy(opts, :date, fn -> Client.http_date() end)

    headers = %{
      "host" => host,
      "date" => date,
      "digest" => Signature.digest(body)
    }

    {:ok, signature} =
      Signature.sign(method, path, headers, key_id: key_id, private_key: private_pem)

    # Plug rejects `host` as a request header; it lives on the conn struct, and
    # the signature covers the value the server will reconstruct from it.
    conn(method, path, body)
    |> Map.put(:host, host)
    |> Plug.Conn.put_req_header("date", date)
    |> Plug.Conn.put_req_header("digest", headers["digest"])
    |> Plug.Conn.put_req_header("signature", signature)
  end

  defp fetcher(public_pem) do
    fn _key_id -> {:ok, public_pem} end
  end

  describe "call/2 with a valid signature" do
    test "passes and assigns the signer", %{private_pem: priv, public_pem: pub} do
      conn =
        signed_conn(priv)
        |> VerifySignature.call(VerifySignature.init(key_fetcher: fetcher(pub)))

      refute conn.halted
      assert conn.assigns.signed == true
      assert conn.assigns.key_id == @key_id
      assert conn.assigns.signer == @actor
    end

    test "exposes the raw body", %{private_pem: priv, public_pem: pub} do
      conn =
        signed_conn(priv, body: ~s({"type":"Create"}))
        |> VerifySignature.call(VerifySignature.init(key_fetcher: fetcher(pub)))

      assert conn.assigns.raw_body == ~s({"type":"Create"})
    end
  end

  describe "call/2 rejections" do
    test "401 when the Signature header is absent" do
      conn =
        conn(:post, "/inbox", "{}")
        |> VerifySignature.call(VerifySignature.init([]))

      assert conn.halted
      assert conn.status == 401
      assert Jason.decode!(conn.resp_body)["error"] == "missing_signature"
    end

    test "401 when the signature does not verify", %{private_pem: priv} do
      {_, other_pub} = Signature.generate_keypair()

      conn =
        signed_conn(priv)
        |> VerifySignature.call(VerifySignature.init(key_fetcher: fetcher(other_pub)))

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body)["error"] == "invalid_signature"
    end

    test "401 when the body was tampered with", %{private_pem: priv, public_pem: pub} do
      conn = signed_conn(priv, body: ~s({"type":"Follow"}))

      # Same signature headers, different body: the digest no longer matches.
      tampered =
        conn(:post, "/inbox", ~s({"type":"Undo"}))
        |> Map.put(:host, "amic.example")
        |> Plug.Conn.put_req_header("date", Plug.Conn.get_req_header(conn, "date") |> hd())
        |> Plug.Conn.put_req_header("digest", Plug.Conn.get_req_header(conn, "digest") |> hd())
        |> Plug.Conn.put_req_header(
          "signature",
          Plug.Conn.get_req_header(conn, "signature") |> hd()
        )
        |> VerifySignature.call(VerifySignature.init(key_fetcher: fetcher(pub)))

      assert tampered.status == 401
      # The digest check catches this before the signature check, and reports
      # the more precise reason.
      assert Jason.decode!(tampered.resp_body)["error"] == "digest_mismatch"
    end

    test "401 when the digest header is absent but the signature covers one", %{
      private_pem: priv,
      public_pem: pub
    } do
      conn = signed_conn(priv)

      stripped =
        conn
        |> Map.put(:req_headers, Enum.reject(conn.req_headers, fn {k, _} -> k == "digest" end))
        |> VerifySignature.call(VerifySignature.init(key_fetcher: fetcher(pub)))

      assert stripped.status == 401
      # Removing a header the signature covers makes the signature itself fail.
      assert Jason.decode!(stripped.resp_body)["error"] == "invalid_signature"
    end

    test "401 when the key cannot be fetched", %{private_pem: priv} do
      failing = fn _key_id -> {:error, {:http_status, 404}} end

      conn =
        signed_conn(priv)
        |> VerifySignature.call(VerifySignature.init(key_fetcher: failing))

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body)["error"] == "key_fetch_failed"
    end

    test "401 when the key fetcher returns no PEM", %{private_pem: priv} do
      empty = fn _key_id -> {:ok, nil} end

      conn =
        signed_conn(priv)
        |> VerifySignature.call(VerifySignature.init(key_fetcher: empty))

      assert conn.status == 401
    end
  end

  describe "optional signing" do
    test "passes an unsigned request when required: false" do
      conn =
        conn(:post, "/inbox", "{}")
        |> VerifySignature.call(VerifySignature.init(required: false))

      refute conn.halted
      assert conn.assigns.signed == false
    end
  end

  describe "Date validation" do
    test "accepts a Date within the window", %{private_pem: priv, public_pem: pub} do
      conn =
        signed_conn(priv)
        |> VerifySignature.call(
          VerifySignature.init(key_fetcher: fetcher(pub), cache_keys: false)
        )

      refute conn.halted
    end

    test "accepts a Date slightly in the past (clock skew)", %{
      private_pem: priv,
      public_pem: pub
    } do
      date = Client.http_date(DateTime.add(DateTime.utc_now(), -60, :second))

      conn =
        signed_conn(priv, date: date)
        |> VerifySignature.call(
          VerifySignature.init(key_fetcher: fetcher(pub), cache_keys: false)
        )

      refute conn.halted
    end

    test "rejects a stale Date", %{private_pem: priv, public_pem: pub} do
      date = Client.http_date(DateTime.add(DateTime.utc_now(), -3600, :second))

      conn =
        signed_conn(priv, date: date)
        |> VerifySignature.call(
          VerifySignature.init(key_fetcher: fetcher(pub), cache_keys: false)
        )

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body)["error"] == "date_out_of_range"
    end

    test "rejects a Date in the future", %{private_pem: priv, public_pem: pub} do
      date = Client.http_date(DateTime.add(DateTime.utc_now(), 3600, :second))

      conn =
        signed_conn(priv, date: date)
        |> VerifySignature.call(
          VerifySignature.init(key_fetcher: fetcher(pub), cache_keys: false)
        )

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body)["error"] == "date_out_of_range"
    end

    test "rejects a malformed Date", %{private_pem: priv, public_pem: pub} do
      conn =
        signed_conn(priv, date: "yesterday")
        |> VerifySignature.call(
          VerifySignature.init(key_fetcher: fetcher(pub), cache_keys: false)
        )

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body)["error"] == "invalid_date"
    end

    test "rejects a request with no Date header", %{private_pem: priv, public_pem: pub} do
      conn = signed_conn(priv)

      stripped =
        conn
        |> Map.put(:req_headers, Enum.reject(conn.req_headers, fn {k, _} -> k == "date" end))
        |> VerifySignature.call(
          VerifySignature.init(key_fetcher: fetcher(pub), cache_keys: false)
        )

      assert stripped.status == 401
      assert Jason.decode!(stripped.resp_body)["error"] == "missing_date"
    end

    test "honours a custom window", %{private_pem: priv, public_pem: pub} do
      date = Client.http_date(DateTime.add(DateTime.utc_now(), -600, :second))

      conn =
        signed_conn(priv, date: date)
        |> VerifySignature.call(
          VerifySignature.init(
            key_fetcher: fetcher(pub),
            cache_keys: false,
            date_window_seconds: 3600
          )
        )

      refute conn.halted
    end
  end

  describe "parse_http_date/1" do
    test "parses RFC 1123" do
      assert {:ok, dt} = VerifySignature.parse_http_date("Sat, 12 Dec 2026 06:58:00 GMT")
      assert dt.year == 2026
      assert dt.month == 12
      assert dt.day == 12
      assert dt.hour == 6
    end

    test "returns :error for garbage" do
      assert :error = VerifySignature.parse_http_date("not a date")
    end

    test "returns :error for an impossible date" do
      assert :error = VerifySignature.parse_http_date("Mon, 45 Dec 2026 99:99:99 GMT")
    end

    test "returns :error for non-binary input" do
      assert :error = VerifySignature.parse_http_date(nil)
    end
  end

  describe "key caching" do
    test "fetches the key once across repeated requests", %{private_pem: priv, public_pem: pub} do
      AmicApi.KeyCache.clear()
      parent = self()

      counting = fn key_id ->
        send(parent, {:fetched, key_id})
        {:ok, pub}
      end

      opts = VerifySignature.init(key_fetcher: counting, cache_keys: true)

      for _ <- 1..3 do
        conn = signed_conn(priv) |> VerifySignature.call(opts)
        refute conn.halted
      end

      assert_received {:fetched, @key_id}
      refute_received {:fetched, @key_id}

      AmicApi.KeyCache.clear()
    end

    test "does not cache when cache_keys is false", %{private_pem: priv, public_pem: pub} do
      AmicApi.KeyCache.clear()
      parent = self()

      counting = fn key_id ->
        send(parent, {:fetched, key_id})
        {:ok, pub}
      end

      opts = VerifySignature.init(key_fetcher: counting, cache_keys: false)

      for _ <- 1..2 do
        conn = signed_conn(priv) |> VerifySignature.call(opts)
        refute conn.halted
      end

      assert_received {:fetched, @key_id}
      assert_received {:fetched, @key_id}
    end
  end

  describe "actor_from_key_id/1" do
    test "strips the fragment" do
      assert VerifySignature.actor_from_key_id("https://a.example/alice#main-key") == @actor
    end

    test "returns the id unchanged when there is no fragment" do
      assert VerifySignature.actor_from_key_id(@actor) == @actor
    end

    test "handles a key id with multiple fragments" do
      assert VerifySignature.actor_from_key_id("https://a.example/alice#a#b") == @actor
    end
  end
end
