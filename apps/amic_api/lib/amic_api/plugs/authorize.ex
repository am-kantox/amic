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

  alias AmicApi.Plugs.VerifySignature
  alias AmicStore.GraphLoader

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

    # Step 1: prove who signed.
    conn = VerifySignature.call(conn, VerifySignature.init(verify_opts(opts)))

    if conn.halted do
      conn
    else
      # Step 2: decide what they may see.
      #
      # `path_params` holds the raw, still-encoded segment, so it must be decoded
      # before it can be compared with a signer id or looked up in the store.
      requested = decode(conn.path_params[actor_param])
      signer = conn.assigns[:signer]

      case authorize(signer, requested) do
        :ok ->
          assign(conn, :authorized_actor, requested)

        {:error, :not_discoverable} ->
          reject(
            conn,
            403,
            "not_discoverable",
            "That actor is not discoverable, so only they may view this graph."
          )

        {:error, :unknown_actor} ->
          reject(conn, 404, "not_found", "That actor is not in the index.")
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
    |> Keyword.put_new(:required, true)
  end

  @doc """
  Whether `signer` may view `requested`'s graph.

  Exposed so the policy can be tested without a connection.
  """
  @spec authorize(String.t() | nil, String.t() | nil) ::
          :ok | {:error, :not_discoverable | :unknown_actor}
  def authorize(nil, _requested), do: {:error, :not_discoverable}

  def authorize(signer, requested) when signer == requested, do: :ok

  def authorize(_signer, requested) when is_binary(requested) do
    case GraphLoader.load_neighbourhood(requested, 0) do
      {:ok, graph} ->
        case Map.get(graph.actors, requested) do
          nil -> {:error, :unknown_actor}
          %{discoverable: true} -> :ok
          _ -> {:error, :not_discoverable}
        end

      {:error, :not_found} ->
        {:error, :unknown_actor}
    end
  end

  def authorize(_signer, _requested), do: {:error, :unknown_actor}

  defp reject(conn, status, code, message) do
    conn
    |> put_resp_content_type("application/activity+json")
    |> send_resp(status, Jason.encode!(%{"error" => code, "message" => message}))
    |> halt()
  end
end
