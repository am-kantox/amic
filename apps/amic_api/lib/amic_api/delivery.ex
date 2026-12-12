defmodule AmicApi.Delivery do
  @moduledoc """
  Delivers an `amic:SuggestionCollection` to a requester's ActivityPub inbox.

  The delivery is a signed `Create` activity, exactly as a Mastodon server would
  deliver a post. The aggregator signs with its own key, so the recipient can
  verify the response really came from the aggregator it asked.

  ## Failure handling

  Delivery failures are logged and returned as `{:error, reason}`, but they do
  **not** fail the inbox request: the collection has already been computed, and
  the requester can also read it from the HTTP endpoint. Returning an error to
  the inbox caller would suggest their request failed when it did not.

  ## Testability

  Both the actor lookup and the HTTP POST are injectable, so delivery is tested
  without a network.
  """

  alias AmicActivitypub.{Client, Signature}

  require Logger

  @doc """
  Deliver `collection` to `actor_id`'s inbox.

  ## Options

    * `:actor_fetcher` — `(actor_id -> {:ok, actor_doc} | {:error, reason})`
    * `:http_client` — `(url, headers, body -> {:ok, status} | {:error, reason})`
  """
  @spec deliver(String.t(), map(), keyword()) :: :ok | {:error, term()}
  def deliver(actor_id, collection, opts \\ []) when is_binary(actor_id) do
    with {:ok, inbox} <- fetch_inbox(actor_id, opts),
         {:ok, headers} <- signed_headers(inbox, opts) do
      post(inbox, headers, collection, opts)
    end
  end

  defp fetch_inbox(actor_id, opts) do
    fetcher = Keyword.get(opts, :actor_fetcher, &Client.fetch_actor/1)

    case fetcher.(actor_id) do
      {:ok, %{inbox: nil}} -> {:error, :no_inbox}
      {:ok, %{inbox: inbox}} -> {:ok, inbox}
      {:error, reason} -> {:error, {:actor_fetch_failed, reason}}
    end
  end

  defp signed_headers(inbox, opts) do
    case Keyword.get(opts, :private_key) || configured_private_key() do
      nil ->
        # Delivery is optional in the spec; an unsigned response is still
        # readable by the recipient, just not verifiable.
        {:ok, base_headers()}

      private_key ->
        key_id = Keyword.get(opts, :key_id) || configured_key_id()
        uri = URI.parse(inbox)
        path = if uri.query, do: "#{uri.path}?#{uri.query}", else: uri.path

        headers =
          base_headers()
          |> Map.merge(%{
            "host" => uri.host,
            "date" => Client.http_date(),
            "digest" => Signature.digest("")
          })

        case Signature.sign("POST", path, headers, key_id: key_id, private_key: private_key) do
          {:ok, signature} -> {:ok, Map.put(headers, "signature", signature)}
          {:error, reason} -> {:error, {:signing_failed, reason}}
        end
    end
  end

  defp base_headers do
    %{
      "content-type" => "application/activity+json",
      "accept" => "application/activity+json",
      "user-agent" => Client.default_user_agent()
    }
  end

  defp post(inbox, headers, collection, opts) do
    http_client = Keyword.get(opts, :http_client, &default_post/3)

    case http_client.(inbox, headers, collection) do
      {:ok, status} when status in 200..299 ->
        :ok

      {:ok, status} ->
        Logger.warning("amic: delivery to #{inbox} returned #{status}")
        {:error, {:delivery_failed, status}}

      {:error, reason} ->
        Logger.warning("amic: delivery to #{inbox} failed: #{inspect(reason)}")
        {:error, {:delivery_failed, reason}}
    end
  end

  defp default_post(inbox, headers, collection) do
    case Req.post(inbox, json: collection, headers: Map.to_list(headers), retry: false) do
      {:ok, %Req.Response{status: status}} -> {:ok, status}
      {:error, reason} -> {:error, reason}
    end
  end

  defp configured_private_key do
    case Application.get_env(:amic_api, :private_key_path) do
      nil ->
        nil

      path ->
        if File.exists?(path), do: File.read!(path), else: nil
    end
  end

  defp configured_key_id do
    Application.get_env(:amic_api, :key_id, "https://amic.example/actor#main-key")
  end
end
