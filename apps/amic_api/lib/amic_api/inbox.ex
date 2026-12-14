defmodule AmicApi.Inbox do
  @moduledoc """
  ActivityPub inbox handling for FEP-7e9f.

  This is the spec's **REQUIRED** delivery path. The HTTP API is the OPTIONAL
  query endpoint; this is how a conforming client actually talks to an
  aggregator.

  ## Accepted activities

  | Activity | Effect |
  |---|---|
  | `Create` wrapping `amic:SuggestionRequest` | Delivers an `amic:SuggestionCollection` to the sender's inbox |
  | `Create` wrapping `amic:OptOut` | Records the opt-out |
  | `Follow` | Accepts, so the aggregator appears in followers collections |
  | `Undo` wrapping `Follow` | Stops following |

  ## Authorisation

  Verification (`AmicApi.Plugs.VerifySignature`) proves *who signed*. This
  module decides *what they may do*:

    * An `amic:OptOut` is accepted **only** when the signing actor is the actor
      named in the object. This is the anti-spoofing rule from the spec.
    * An `amic:SuggestionRequest` is accepted when the requester is the person
      of interest, or when that person is `discoverable: true`. Generating
      suggestions for a third party reveals information about their
      subscriptions, so it is refused by default.

  ## Why policy lives here and not in the plug

  The plug is reusable and knows nothing about Amic's domain. Mixing
  authorisation into it would make every future endpoint inherit rules it does
  not want.
  """

  alias AmicActivitypub.Client
  alias AmicApi.{Delivery, Suggestions}
  alias AmicCore.{Request, Suggestion}
  alias AmicStore.{Actor, Repo}

  require Logger

  @type result :: {:ok, map()} | {:error, term()}

  @doc """
  Handle a verified inbox delivery.

  `conn` must already carry `assigns[:signer]` from `VerifySignature`.

  ## Options

    * `:deliver` — `(actor_id, collection_map -> :ok | {:error, _})`, injectable
      for tests
  """
  @spec handle(map(), map(), keyword()) :: result()
  def handle(conn, activity, opts \\ []) do
    signer = conn.assigns[:signer]

    case activity do
      %{"type" => "Create", "object" => object} ->
        handle_create(signer, object, opts)

      %{"type" => "Follow"} = follow ->
        maybe_deliver_accept(signer, follow, opts)
        {:ok, %{"status" => "accepted", "activity" => "Follow"}}

      %{"type" => "Undo", "object" => %{"type" => "Follow"}} ->
        {:ok, %{"status" => "accepted", "activity" => "Undo"}}

      %{"type" => other} ->
        {:error, {:unsupported_activity, other}}

      _ ->
        {:error, :malformed_activity}
    end
  end

  defp handle_create(signer, object, opts) do
    case object do
      %{"type" => "amic:OptOut"} ->
        handle_opt_out(signer, object)

      %{"type" => "amic:SuggestionRequest"} ->
        handle_request(signer, object, opts)

      %{"type" => other} ->
        {:error, {:unsupported_object, other}}

      _ ->
        {:error, :malformed_object}
    end
  end

  # The anti-spoofing rule: you may only opt yourself out.
  defp handle_opt_out(signer, object) do
    target = Map.get(object, "actor")

    cond do
      is_nil(target) ->
        {:error, :missing_optout_actor}

      target != signer ->
        Logger.warning("amic: opt-out spoofing attempt: #{signer} tried to opt out #{target}")
        {:error, :optout_actor_mismatch}

      true ->
        case Suggestions.opt_out(target) do
          :ok -> {:ok, %{"status" => "accepted", "actor" => target}}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp handle_request(signer, object, opts) do
    with {:ok, request} <- Request.from_map(object),
         :ok <- authorise_request(signer, request),
         {:ok, collection} <- Suggestions.for_request(request, aggregator: aggregator_id()),
         :ok <- deliver(signer, collection, opts) do
      {:ok, Suggestion.to_map(collection)}
    end
  end

  # A request for yourself is always fine. A request for someone else reveals
  # their subscriptions by differencing, so it needs that person to be
  # discoverable.
  defp authorise_request(signer, %Request{person_of_interest: poi}) do
    cond do
      signer == poi ->
        :ok

      discoverable?(poi) ->
        :ok

      true ->
        {:error, :third_party_request_refused}
    end
  end

  defp discoverable?(ap_id) do
    case Repo.get_by(Actor, ap_id: ap_id) do
      %Actor{discoverable: true} -> true
      _ -> false
    end
  end

  defp maybe_deliver_accept(_signer, _follow, deliver: :skip), do: :ok

  defp maybe_deliver_accept(signer, follow, opts) when is_binary(signer) do
    case Keyword.get(opts, :deliver_accept) do
      :skip ->
        :ok

      fun when is_function(fun, 2) ->
        fun.(signer, follow)

      nil ->
        # Only enqueue Accept when a real deliverer is active (not a test stub
        # overriding `:deliver` alone).
        if Keyword.has_key?(opts, :deliver) do
          :ok
        else
          accept = %{
            "@context" => "https://www.w3.org/ns/activitystreams",
            "id" => "#{aggregator_id()}/activities/#{unique_id()}",
            "type" => "Accept",
            "actor" => aggregator_id(),
            "to" => [signer],
            "object" => follow
          }

          Delivery.enqueue_activity(signer, accept)
        end
    end
  end

  defp maybe_deliver_accept(_signer, _follow, _opts), do: :ok

  defp unique_id do
    :crypto.strong_rand_bytes(12) |> Base.url_encode64(padding: false)
  end

  defp deliver(_signer, _collection, deliver: :skip), do: :ok

  defp deliver(signer, collection, opts) do
    deliverer = Keyword.get(opts, :deliver, &Delivery.enqueue/2)
    deliverer.(signer, Suggestion.to_map(collection))
  end

  defp aggregator_id do
    Application.get_env(:amic_api, :aggregator_id, "https://amic.example/actor")
  end

  @doc """
  Parse a raw inbox body into an activity map.
  """
  @spec parse(binary()) :: {:ok, map()} | {:error, term()}
  def parse(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      {:ok, _} -> {:error, :malformed_activity}
      {:error, _} -> {:error, :invalid_json}
    end
  end

  @doc """
  The public key a remote instance would use to verify our deliveries.

  Exposed so the actor document can advertise it.
  """
  @spec public_key_pem() :: String.t() | nil
  def public_key_pem do
    case Application.get_env(:amic_api, :public_key_pem) do
      nil -> nil
      pem -> pem
    end
  end

  @doc false
  # Kept for symmetry with Client; unused network helper lives in Delivery.
  def client, do: Client
end
