defmodule AmicApi.Plugs.VerifySignature do
  @moduledoc """
  Verifies an inbound HTTP Signature and establishes the signing actor.

  FEP-7e9f requires this for `amic:OptOut`: an aggregator MUST reject an opt-out
  unless the signing actor is the actor named in the object. Without it, anyone
  could remove anyone else from recommendations.

  ## Verification is two steps

  1. **Cryptographic** — the signature must verify against the public key
     published at `keyId`. This proves the request came from whoever controls
     that key.
  2. **Authorisational** — the caller decides whether the verified key is
     *allowed* to do what it is asking. This plug only does step 1; it puts the
     verified `keyId` and its owning actor id into `conn.assigns` and leaves
     the policy to the route.

  Conflating the two is the classic mistake: a valid signature from actor A
  proves A signed it, not that A may act on behalf of B.

  ## Key fetching

  `keyId` points at a remote actor document. Fetching it is a network call, so
  the fetcher is injectable (`:key_fetcher`) — tests use a fake, production uses
  `AmicActivitypub.Client`.

  ## Failure modes

  Every failure is a `401` with a specific error code, so a client can tell
  "you did not sign this" from "your signature is wrong" from "I could not
  fetch your key". A generic 401 would make debugging federation impossible.
  """

  import Plug.Conn

  alias AmicActivitypub.{Client, Signature}
  alias AmicApi.KeyCache

  @behaviour Plug

  @doc """
  Plug entry point.

  ## Options

    * `:key_fetcher` — `(key_id -> {:ok, pem} | {:error, reason})`
    * `:required` — when false, an unsigned request passes through with
      `assigns[:signed] = false` (default `true`)
  """
  @impl Plug
  def init(opts), do: Map.new(opts)

  @impl Plug
  def call(conn, opts) do
    required = Map.get(opts, :required, true)

    case get_req_header(conn, "signature") do
      [] ->
        if required do
          reject(conn, "missing_signature", "This endpoint requires an HTTP Signature.")
        else
          assign(conn, :signed, false)
        end

      [_signature] ->
        verify(conn, opts)

      _multiple ->
        reject(conn, "multiple_signatures", "Send exactly one Signature header.")
    end
  end

  defp verify(conn, opts) do
    with {:ok, body, conn} <- read_body(conn),
         {:ok, sig} <- Signature.parse_signature_header(get_signature_header(conn)),
         {:ok, key_id} <- require_key_id(sig),
         :ok <- require_signed_headers(conn, sig),
         :ok <- verify_date(conn, opts),
         :ok <- verify_digest(conn, body),
         {:ok, pem, owner} <- fetch_key(key_id, opts),
         {:ok, verified_key_id} <- verify_crypto(conn, body, pem) do
      signer = owner || actor_from_key_id(verified_key_id)

      conn
      |> assign(:signed, true)
      |> assign(:key_id, verified_key_id)
      |> assign(:signer, signer)
      |> assign(:raw_body, body)
    else
      {:error, :missing_key_id} ->
        reject(conn, "missing_key_id", "Signature header has no keyId.")

      {:error, :missing_signature} ->
        reject(conn, "missing_signature", "This endpoint requires an HTTP Signature.")

      {:error, {:unsigned_required_header, header}} ->
        reject(
          conn,
          "unsigned_required_header",
          "Signature must cover the #{header} header."
        )

      {:error, :invalid_signature} ->
        reject(conn, "invalid_signature", "Signature does not verify against the key.")

      {:error, :digest_mismatch} ->
        reject(conn, "digest_mismatch", "Digest header does not match the request body.")

      {:error, :missing_digest} ->
        reject(conn, "missing_digest", "A Digest header is required for requests with a body.")

      {:error, :missing_date} ->
        reject(conn, "missing_date", "A Date header is required.")

      {:error, :invalid_date} ->
        reject(conn, "invalid_date", "The Date header could not be parsed.")

      {:error, :date_out_of_range} ->
        reject(conn, "date_out_of_range", "The Date header is too far from the current time.")

      {:error, {:missing_header, name}} ->
        reject(
          conn,
          "missing_signed_header",
          "Signature covers a header that was not sent: #{name}."
        )

      {:error, {:key_fetch_failed, reason}} ->
        reject(conn, "key_fetch_failed", "Could not fetch the signing key: #{inspect(reason)}.")

      {:error, reason} ->
        reject(conn, "signature_error", "Signature could not be verified: #{inspect(reason)}.")
    end
  end

  defp require_signed_headers(conn, %{headers: signed_headers}) do
    required =
      if conn.method in ["POST", "PUT", "PATCH"] do
        ["(request-target)", "host", "date", "digest"]
      else
        ["(request-target)", "host", "date"]
      end

    case Enum.find(required, &(&1 not in signed_headers)) do
      nil -> :ok
      missing -> {:error, {:unsigned_required_header, missing}}
    end
  end

  # Replay protection.
  #
  # A captured signed request stays valid forever unless the timestamp is
  # checked: the signature covers the Date header, but nothing forces that
  # header to be recent. Rejecting requests whose Date is too far from now
  # bounds the window in which a replay works.
  #
  # The window is symmetric because clock skew between instances is real.
  defp verify_date(conn, opts) do
    window = Map.get(opts, :date_window_seconds, default_date_window())
    now = Map.get(opts, :now, DateTime.utc_now())

    case get_req_header(conn, "date") do
      [] ->
        {:error, :missing_date}

      [date | _] ->
        case parse_http_date(date) do
          {:ok, sent_at} ->
            if abs(DateTime.diff(now, sent_at, :second)) <= window do
              :ok
            else
              {:error, :date_out_of_range}
            end

          :error ->
            {:error, :invalid_date}
        end
    end
  end

  defp default_date_window do
    Application.get_env(:amic_api, :date_window_seconds, 300)
  end

  @doc """
  Parse an RFC 1123 date, as used by the `Date` header.

  Returns `{:ok, DateTime.t()}` or `:error`. `:httpd_util` raises on malformed
  input rather than returning an error, so this rescues.
  """
  @spec parse_http_date(String.t()) :: {:ok, DateTime.t()} | :error
  def parse_http_date(value) when is_binary(value) do
    case :httpd_util.convert_request_date(String.to_charlist(value)) do
      {{year, month, day}, {hour, min, sec}} ->
        with {:ok, date} <- Date.new(year, month, day),
             {:ok, time} <- Time.new(hour, min, sec),
             {:ok, datetime} <- DateTime.new(date, time, "Etc/UTC") do
          {:ok, datetime}
        else
          _ -> :error
        end

      _other ->
        :error
    end
  rescue
    _ -> :error
  end

  def parse_http_date(_), do: :error

  # A signature covers the *digest header*, not the body. Without this check an
  # attacker could replay a valid signature with a different body and the
  # signature would still verify, because the digest header it covered is
  # unchanged. Validating the digest against the actual body closes that hole.
  defp verify_digest(conn, body) do
    case get_req_header(conn, "digest") do
      [] ->
        if conn.method in ["POST", "PUT", "PATCH"] do
          {:error, :missing_digest}
        else
          :ok
        end

      [digest | _] ->
        case String.split(digest, "=", parts: 2) do
          ["SHA-256", _encoded] ->
            if Plug.Crypto.secure_compare(digest, Signature.digest(body)),
              do: :ok,
              else: {:error, :digest_mismatch}

          _other ->
            # An algorithm we do not implement; refuse rather than guess.
            {:error, :digest_mismatch}
        end
    end
  end

  defp get_signature_header(conn) do
    case get_req_header(conn, "signature") do
      [signature] -> signature
      _ -> nil
    end
  end

  defp require_key_id(%{key_id: nil}), do: {:error, :missing_key_id}
  defp require_key_id(%{key_id: key_id}), do: {:ok, key_id}

  defp fetch_key(key_id, opts) do
    fetcher = Map.get(opts, :key_fetcher, &default_fetcher/1)

    # Cache successful fetches so a busy inbox does not hammer remote instances
    # on every request. Failures are not cached, so a transient blip does not
    # pin a bad answer.
    result =
      if Map.get(opts, :cache_keys, true) do
        KeyCache.fetch(key_id, fetcher)
      else
        fetcher.(key_id)
      end

    case result do
      {:ok, %{pem: pem, owner: owner}} when is_binary(pem) -> {:ok, pem, owner}
      {:ok, pem} when is_binary(pem) -> {:ok, pem, nil}
      {:error, reason} -> {:error, {:key_fetch_failed, reason}}
      other -> {:error, {:key_fetch_failed, {:unexpected, other}}}
    end
  end

  # Fetch the actor document at keyId and pull out its public key and owner.
  defp default_fetcher(key_id) do
    case Client.fetch_actor(key_id) do
      {:ok, %{public_key_pem: pem, public_key_owner: owner, id: id}} when is_binary(pem) ->
        {:ok, %{pem: pem, owner: owner || id}}

      {:ok, _} ->
        {:error, :no_public_key}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp verify_crypto(conn, body, pem) do
    method = conn.method
    path = request_path(conn)

    # Preserve the actual Host header (including non-standard ports like :4000)
    # when present, falling back to `conn.host` for Plug.Test connections.
    host_header =
      case get_req_header(conn, "host") do
        [h | _] when h != "" -> h
        _ -> conn.host
      end

    headers =
      conn.req_headers
      |> Map.new()
      |> Map.merge(%{
        "host" => host_header,
        "digest" => digest_of(conn, body)
      })

    Signature.verify(method, path, headers, pem)
  end

  # The digest header the client sent, or a computed one when absent. The
  # signature covers whatever the client actually sent, so we must use the
  # received value rather than recomputing it.
  defp digest_of(conn, _body) do
    case get_req_header(conn, "digest") do
      [digest | _] -> digest
      [] -> ""
    end
  end

  defp request_path(conn) do
    case conn.query_string do
      "" -> conn.request_path
      qs -> conn.request_path <> "?" <> qs
    end
  end

  @doc """
  Derive the actor id from a `keyId`.

  ActivityPub keys conventionally live at `<actor>#main-key`, so stripping the
  fragment gives the owner. A `keyId` without a fragment is treated as the actor
  id itself.
  """
  @spec actor_from_key_id(String.t()) :: String.t()
  def actor_from_key_id(key_id) do
    case String.split(key_id, "#", parts: 2) do
      [actor] -> actor
      [actor, _fragment] -> actor
    end
  end

  defp reject(conn, code, message) do
    conn
    |> put_resp_content_type("application/activity+json")
    |> send_resp(401, Jason.encode!(%{"error" => code, "message" => message}))
    |> halt()
  end
end
