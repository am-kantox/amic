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
  Deliver `collection` (wrapped in a `Create` activity) to `actor_id`'s inbox.

  ## Options

    * `:actor_fetcher` — `(actor_id -> {:ok, actor_doc} | {:error, reason})`
    * `:http_client` — `(url, headers, body -> {:ok, status} | {:error, reason})`
    * `:aggregator` — aggregator actor id for the `Create` wrapper
  """
  @spec deliver(String.t(), map(), keyword()) :: :ok | {:error, term()}
  def deliver(actor_id, collection, opts \\ []) when is_binary(actor_id) do
    activity = wrap_create(actor_id, collection, opts)
    deliver_activity(actor_id, activity, opts)
  end

  @doc """
  Deliver an ActivityPub `Accept` activity for an incoming `Follow`.
  """
  @spec deliver_accept(String.t(), map(), keyword()) :: :ok | {:error, term()}
  def deliver_accept(actor_id, follow_activity, opts \\ []) when is_binary(actor_id) do
    aggregator = Keyword.get(opts, :aggregator, aggregator_id())

    accept = %{
      "@context" => "https://www.w3.org/ns/activitystreams",
      "id" => "#{aggregator}/activities/#{unique_id()}",
      "type" => "Accept",
      "actor" => aggregator,
      "to" => [actor_id],
      "object" => follow_activity
    }

    deliver_activity(actor_id, accept, opts)
  end

  @doc """
  Enqueue asynchronous delivery of `collection` via Oban when available, falling
  back to direct delivery if Oban is not started.
  """
  @spec enqueue(String.t(), map(), keyword()) :: :ok | {:error, term()}
  def enqueue(actor_id, collection, opts \\ []) when is_binary(actor_id) do
    activity = wrap_create(actor_id, collection, opts)
    enqueue_activity(actor_id, activity, opts)
  end

  @doc """
  Enqueue asynchronous delivery of an arbitrary ActivityPub activity via Oban.
  """
  @spec enqueue_activity(String.t(), map(), keyword()) :: :ok | {:error, term()}
  def enqueue_activity(actor_id, activity, opts \\ []) when is_binary(actor_id) do
    job = AmicApi.Worker.DeliverActivity.new(%{"actor_id" => actor_id, "activity" => activity})

    case Oban.insert(job) do
      {:ok, _job} -> :ok
      {:error, _reason} -> deliver_activity(actor_id, activity, opts)
    end
  rescue
    _ -> deliver_activity(actor_id, activity, opts)
  end

  @doc """
  Enqueue asynchronous delivery of an arbitrary ActivityPub activity signed by
  a local registered user (`sender_user_id` is stored in Oban args, never the
  raw private key).
  """
  @spec enqueue_activity_as_user(AmicStore.LocalUser.t(), String.t(), map(), keyword()) ::
          :ok | {:error, term()}
  def enqueue_activity_as_user(%{id: user_id} = user, actor_id, activity, opts \\ [])
      when is_binary(actor_id) do
    job =
      AmicApi.Worker.DeliverActivity.new(%{
        "actor_id" => actor_id,
        "activity" => activity,
        "sender_user_id" => user_id
      })

    case Oban.insert(job) do
      {:ok, _job} ->
        :ok

      {:error, _reason} ->
        deliver_activity_as_user(user, actor_id, activity, opts)
    end
  rescue
    _ -> deliver_activity_as_user(user, actor_id, activity, opts)
  end

  @doc """
  Sign with `user`'s RSA key and POST `activity` to `actor_id`'s inbox.
  """
  @spec deliver_activity_as_user(AmicStore.LocalUser.t(), String.t(), map(), keyword()) ::
          :ok | {:error, term()}
  def deliver_activity_as_user(user, actor_id, activity, opts \\ []) when is_binary(actor_id) do
    with {:ok, private_key} <- AmicStore.Accounts.decrypt_private_key(user) do
      opts =
        opts
        |> Keyword.put(:private_key, private_key)
        |> Keyword.put(:key_id, AmicApi.UserFederation.key_id(user))

      deliver_activity(actor_id, activity, opts)
    end
  end

  @doc """
  Sign and POST an arbitrary ActivityPub `activity` map to `actor_id`'s inbox.
  """
  @spec deliver_activity(String.t(), map(), keyword()) :: :ok | {:error, term()}
  def deliver_activity(actor_id, activity, opts \\ []) when is_binary(actor_id) do
    raw_body = Jason.encode!(activity)

    with {:ok, inbox} <- fetch_inbox(actor_id, opts),
         {:ok, headers} <- signed_headers(inbox, raw_body, opts) do
      post(inbox, headers, raw_body, opts)
    end
  end

  defp wrap_create(_actor_id, %{"type" => "Create"} = activity, _opts), do: activity

  defp wrap_create(actor_id, collection, opts) do
    aggregator = Keyword.get(opts, :aggregator, aggregator_id())

    %{
      "@context" => [
        "https://www.w3.org/ns/activitystreams",
        "https://w3id.org/fep/7e9f"
      ],
      "id" => "#{aggregator}/activities/#{unique_id()}",
      "type" => "Create",
      "actor" => aggregator,
      "to" => [actor_id],
      "object" => collection
    }
  end

  defp unique_id do
    :crypto.strong_rand_bytes(12) |> Base.url_encode64(padding: false)
  end

  defp aggregator_id do
    Application.get_env(:amic_api, :aggregator_id, "https://amic.example/actor")
  end

  defp fetch_inbox(actor_id, opts) do
    fetcher = Keyword.get(opts, :actor_fetcher, &Client.fetch_actor/1)

    case fetcher.(actor_id) do
      {:ok, %{inbox: nil}} -> {:error, :no_inbox}
      {:ok, %{inbox: inbox}} -> {:ok, inbox}
      {:error, reason} -> {:error, {:actor_fetch_failed, reason}}
    end
  end

  defp signed_headers(inbox, raw_body, opts) do
    digest = Signature.digest(raw_body)

    case Keyword.get(opts, :private_key) || configured_private_key() do
      nil ->
        {:ok, Map.put(base_headers(), "digest", digest)}

      private_key ->
        key_id = Keyword.get(opts, :key_id) || configured_key_id()
        uri = URI.parse(inbox)
        path = if uri.query, do: "#{uri.path}?#{uri.query}", else: uri.path || "/"

        host =
          if uri.port && uri.port not in [80, 443] do
            "#{uri.host}:#{uri.port}"
          else
            uri.host
          end

        headers =
          base_headers()
          |> Map.merge(%{
            "host" => host,
            "date" => Client.http_date(),
            "digest" => digest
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

  defp post(inbox, headers, raw_body, opts) do
    http_client = Keyword.get(opts, :http_client, &default_post/3)

    case http_client.(inbox, headers, raw_body) do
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

  defp default_post(inbox, headers, raw_body) do
    if not Client.safe_url?(inbox) do
      {:error, :unsafe_url}
    else
      case Req.post(inbox, body: raw_body, headers: Map.to_list(headers), retry: false) do
        {:ok, %Req.Response{status: status}} -> {:ok, status}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp configured_private_key do
    case Application.get_env(:amic_api, :private_key_path) do
      nil ->
        nil

      path ->
        File.read!(path)
    end
  end

  defp configured_key_id do
    Application.get_env(:amic_api, :key_id, "https://amic.example/actor#main-key")
  end
end
