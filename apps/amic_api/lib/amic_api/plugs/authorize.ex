defmodule AmicApi.Plugs.Authorize do
  @moduledoc """
  Authorises a request by the Fediverse identity that signed it.

  ## The idea

  Amic has no accounts and no passwords. It does not need them: the Fediverse
  already has an identity system, and an actor's instance vouches for them by
  publishing their public key. A client that can sign a request with that key has
  proven it controls the actor — which is exactly the claim "this is my graph"
  requires.

  So authorization is: **verify the HTTP Signature, then check the verified
  signer is the actor whose data is being requested.**

  ## Two steps, deliberately separate

  1. `AmicApi.Plugs.VerifySignature` proves *who signed*.
  2. This plug decides *what they may see*.

  Conflating them is the classic mistake. A valid signature from actor A proves A
  signed the request, not that A is entitled to B's graph.

  ## Policy

  | Request | Allowed when |
  |---|---|
  | Own graph | The signer is the requested actor |
  | Someone else's graph | The requested actor is `discoverable: true` |

  A non-discoverable actor's graph is private to them. That is what
  `discoverable: false` means, and honouring it is the whole point of asking.

  ## Why unsigned requests are rejected rather than degraded

  A degraded response ("here is a redacted graph") is worse than a clear 401: it
  teaches a client that it almost worked. The error names the missing piece so
  the client can fix it.
  """

  import Plug.Conn

  alias AmicApi.{ActorId, AutoCrawl, UserFederation}
  alias AmicApi.Plugs.VerifySignature
  alias AmicStore.{Actor, LocalUser}

  @behaviour Plug

  @doc """
  Plug entry point.

  ## Options

    * `:actor_param` — the path param naming the requested actor
      (default `"ap_id"`)
    * `:key_fetcher` — passed through to `VerifySignature`
    * `:cache_keys` — passed through to `VerifySignature`
  """
  @impl Plug
  def init(opts), do: Map.new(opts)

  @impl Plug
  def call(conn, opts) do
    actor_param = Map.get(opts, :actor_param, "ap_id")

    # Step 1: verify signature if present (unsigned requests are allowed only
    # for `discoverable: true` actors).
    conn = VerifySignature.call(conn, VerifySignature.init(verify_opts(opts)))

    if conn.halted do
      conn
    else
      # Step 2: decide what they may see.
      #
      # `path_params` holds the raw, still-encoded segment, so it must be decoded
      # before it can be compared with a signer id or looked up in the store.
      requested = decode(conn.path_params[actor_param])
      signer = effective_signer(conn, requested)

      case authorize(signer, requested) do
        :ok ->
          assign(conn, :authorized_actor, ActorId.resolve_id(requested))

        {:error, :missing_signature} ->
          reject(
            conn,
            401,
            "missing_signature",
            "That actor is not discoverable; an HTTP Signature from that actor is required."
          )

        {:error, :not_discoverable} ->
          reject(
            conn,
            403,
            "not_discoverable",
            "That actor is not discoverable, so only they may view this graph."
          )

        {:error, :unknown_actor} ->
          case AutoCrawl.maybe_enqueue(requested) do
            {:queued, queued_actor} ->
              conn
              |> put_resp_content_type("application/activity+json")
              |> send_resp(
                202,
                Jason.encode!(%{
                  "status" => "crawl_queued",
                  "actor" => queued_actor,
                  "message" =>
                    "That actor is not in the index yet. A polite crawl has been queued — try again in an hour."
                })
              )
              |> halt()

            :skipped ->
              reject(conn, 404, "not_found", "That actor is not in the index.")
          end
      end
    end
  end

  defp decode(nil), do: nil
  defp decode(value) when is_binary(value), do: URI.decode(value)
  defp decode(value), do: value

  defp verify_opts(opts) do
    opts
    |> Map.take([:key_fetcher, :cache_keys, :required, :date_window_seconds, :now])
    |> Map.to_list()
    |> Keyword.put_new(:required, false)
  end

  @doc """
  Whether `signer` may view `requested`'s graph.

  Exposed so the policy can be tested without a connection.
  """
  @spec authorize(String.t() | nil, String.t() | nil) ::
          :ok | {:error, :missing_signature | :not_discoverable | :unknown_actor}
  def authorize(signer, requested) when is_binary(signer) and signer == requested, do: :ok

  def authorize(signer, requested) when is_binary(requested) do
    case ActorId.resolve(requested) do
      :not_found ->
        {:error, :unknown_actor}

      {:ok, %Actor{ap_id: ap_id}} when is_binary(signer) and signer == ap_id ->
        :ok

      {:ok, %Actor{discoverable: true}} ->
        :ok

      {:ok, %Actor{discoverable: false}} ->
        if is_nil(signer), do: {:error, :missing_signature}, else: {:error, :not_discoverable}
    end
  end

  def authorize(_signer, _requested), do: {:error, :unknown_actor}

  @doc """
  Determine the verified identity for `conn` when requesting `requested`:

    * If the request carried a verified HTTP Signature, use `conn.assigns[:signer]`.
    * Otherwise, if a signed-in browser session (`conn.assigns[:current_user]`)
      owns `requested` (matching either `external_ap_id` from Fediverse OAuth or
      the local actor ID), treat that canonical actor ID as the verified signer.
  """
  @spec effective_signer(Plug.Conn.t(), String.t() | nil) :: String.t() | nil
  def effective_signer(conn, requested) do
    case conn.assigns[:signer] do
      signer when is_binary(signer) ->
        signer

      _ ->
        session_owner_for(conn.assigns[:current_user], requested)
    end
  end

  defp session_owner_for(%LocalUser{status: "active"} = user, requested)
       when is_binary(requested) do
    canonical = ActorId.resolve_id(requested)
    local_id = UserFederation.actor_id(user)

    cond do
      is_binary(user.external_ap_id) and user.external_ap_id == canonical ->
        user.external_ap_id

      local_id == canonical ->
        local_id

      true ->
        nil
    end
  end

  defp session_owner_for(_, _), do: nil

  defp reject(conn, status, code, message) do
    conn
    |> put_resp_content_type("application/activity+json")
    |> send_resp(status, Jason.encode!(%{"error" => code, "message" => message}))
    |> halt()
  end
end
