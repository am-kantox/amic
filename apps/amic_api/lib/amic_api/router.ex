defmodule AmicApi.Router do
  @moduledoc """
  HTTP surface for FEP-7e9f.

  Exposes the specification's request model over plain HTTP, so clients that are
  not ActivityPub-aware can still ask for suggestions:

      GET  /health
      GET  /actor                     the amic:Aggregator document
      POST /v1/suggestions            body: amic:SuggestionRequest
      POST /v1/optout                 body: {"actor": "<ap_id>"}
      GET  /v1/optout/:ap_id          whether an actor has opted out

  ## Why plain HTTP as well as ActivityPub

  The FEP defines inbox delivery as the REQUIRED path. This HTTP surface is the
  OPTIONAL query endpoint the spec allows an aggregator to advertise via
  `amic:queryEndpoint`. It exists because most clients that would consume
  suggestions are web apps, not ActivityPub servers, and asking them to
  implement HTTP Signatures and inbox delivery to read a list of names is a
  barrier with no security benefit — the data is public.

  ## Error handling

  Every error returns a JSON body with an `error` key and an appropriate status.
  Malformed JSON is `400`, an unknown person of interest is `404`, and an
  unexpected failure is `500`. The router never crashes on bad input.
  """

  use Plug.Router

  require Logger

  alias AmicApi.{Delivery, Inbox, Suggestions}
  alias AmicApi.Plugs.VerifySignature
  alias AmicCore.{Request, Suggestion}

  plug(:match)
  plug(:put_json_content_type)
  plug(:dispatch)

  @doc """
  The aggregator actor id, used as `attributedTo` on responses.
  """
  @spec aggregator_id() :: String.t()
  def aggregator_id do
    Application.get_env(:amic_api, :aggregator_id, "https://amic.example/actor")
  end

  # Defined before the routes: `use Plug.Router` expands them inline, so a
  # private helper referenced inside a route must already exist at that point.
  defp load_or_error(ap_id) do
    case AmicStore.GraphLoader.load_neighbourhood(ap_id, 2) do
      {:ok, graph} -> {:ok, graph}
      {:error, :not_found} -> {:error, :person_of_interest_not_found}
    end
  end

  defp put_json_content_type(conn, _opts) do
    Plug.Conn.put_resp_content_type(conn, "application/activity+json")
  end

  get "/health" do
    send_json(conn, 200, %{"status" => "ok", "service" => "amic"})
  end

  get "/actor" do
    send_json(conn, 200, actor_document())
  end

  post "/v1/suggestions" do
    with {:ok, body, conn} <- read_body(conn),
         {:ok, decoded} <- decode(body),
         {:ok, request} <- Request.from_map(decoded),
         {:ok, collection} <- Suggestions.for_request(request, aggregator: aggregator_id()) do
      send_json(conn, 200, Suggestion.to_map(collection))
    else
      {:error, :invalid_json} ->
        send_error(conn, 400, "invalid_json", "Request body is not valid JSON.")

      {:error, :missing_type} ->
        send_error(conn, 400, "missing_type", "Body must be an amic:SuggestionRequest.")

      {:error, {:unexpected_type, type}} ->
        send_error(conn, 400, "unexpected_type", "Expected amic:SuggestionRequest, got #{type}.")

      {:error, :missing_person_of_interest} ->
        send_error(conn, 400, "missing_person_of_interest", "personOfInterest is required.")

      {:error, :invalid_person_of_interest} ->
        send_error(conn, 400, "invalid_person_of_interest", "personOfInterest must be a string.")

      {:error, :person_of_interest_not_found} ->
        send_error(conn, 404, "not_found", "That actor is not in the index.")

      {:error, {:unknown_seed, _}} ->
        send_error(conn, 404, "not_found", "That actor is not in the index.")

      {:error, reason} ->
        Logger.error("amic: suggestion request failed: #{inspect(reason)}")
        send_error(conn, 500, "internal_error", "Could not generate suggestions.")
    end
  end

  # Opt-out requires a signature: FEP-7e9f forbids letting anyone remove someone
  # else from recommendations. The signer must be the actor being opted out.
  post "/v1/optout" do
    conn = VerifySignature.call(conn, VerifySignature.init(verify_opts()))

    if conn.halted do
      conn
    else
      handle_optout(conn)
    end
  end

  defp handle_optout(conn) do
    body = conn.assigns[:raw_body] || ""
    signer = conn.assigns[:signer]

    with {:ok, decoded} <- decode(body),
         {:ok, actor} <- fetch_actor(decoded),
         :ok <- authorise_optout(signer, actor),
         :ok <- Suggestions.opt_out(actor) do
      send_json(conn, 202, %{"status" => "accepted", "actor" => actor})
    else
      {:error, :invalid_json} ->
        send_error(conn, 400, "invalid_json", "Request body is not valid JSON.")

      {:error, :missing_actor} ->
        send_error(conn, 400, "missing_actor", "Body must contain an \"actor\" id.")

      {:error, :optout_actor_mismatch} ->
        send_error(
          conn,
          403,
          "optout_actor_mismatch",
          "You may only opt out the actor that signed this request."
        )

      {:error, reason} ->
        Logger.error("amic: opt-out failed: #{inspect(reason)}")
        send_error(conn, 500, "internal_error", "Could not record the opt-out.")
    end
  end

  # The anti-spoofing rule, shared with the inbox path.
  defp authorise_optout(signer, actor) do
    if signer == actor, do: :ok, else: {:error, :optout_actor_mismatch}
  end

  # The spec's REQUIRED delivery path. Signature verification happens in a plug
  # so the policy in AmicApi.Inbox can assume a verified signer.
  post "/inbox" do
    conn = VerifySignature.call(conn, VerifySignature.init(verify_opts()))

    if conn.halted do
      conn
    else
      handle_inbox(conn)
    end
  end

  defp handle_inbox(conn) do
    body = conn.assigns[:raw_body] || ""

    with {:ok, activity} <- Inbox.parse(body),
         {:ok, result} <- Inbox.handle(conn, activity, inbox_opts()) do
      send_json(conn, 202, result)
    else
      {:error, :invalid_json} ->
        send_error(conn, 400, "invalid_json", "Inbox body is not valid JSON.")

      {:error, :malformed_activity} ->
        send_error(conn, 400, "malformed_activity", "Body must be an ActivityPub activity.")

      {:error, {:unsupported_activity, type}} ->
        send_error(conn, 422, "unsupported_activity", "Unsupported activity type: #{type}.")

      {:error, {:unsupported_object, type}} ->
        send_error(conn, 422, "unsupported_object", "Unsupported object type: #{type}.")

      {:error, :optout_actor_mismatch} ->
        send_error(
          conn,
          403,
          "optout_actor_mismatch",
          "You may only opt out the actor that signed this request."
        )

      {:error, :missing_optout_actor} ->
        send_error(conn, 400, "missing_optout_actor", "amic:OptOut requires an actor.")

      {:error, :third_party_request_refused} ->
        send_error(
          conn,
          403,
          "third_party_request_refused",
          "That actor is not discoverable, so suggestions may not be requested for them."
        )

      {:error, :person_of_interest_not_found} ->
        send_error(conn, 404, "not_found", "That actor is not in the index.")

      {:error, reason} ->
        Logger.error("amic: inbox handling failed: #{inspect(reason)}")
        send_error(conn, 500, "internal_error", "Could not process the activity.")
    end
  end

  defp verify_opts do
    Application.get_env(:amic_api, :verify_opts, [])
  end

  defp inbox_opts do
    Application.get_env(:amic_api, :inbox_opts, deliver: Delivery)
  end

  get "/v1/optout/:ap_id" do
    ap_id = URI.decode(ap_id)

    send_json(conn, 200, %{
      "actor" => ap_id,
      "optedOut" => Suggestions.opted_out?(ap_id)
    })
  end

  # Budget visibility: how much of each host's daily allowance is left. Read-only
  # and unauthenticated — it reveals nothing about users, only about our own
  # politeness, and an operator who wants to audit that should not need a key.
  get "/v1/budgets" do
    rows = AmicStore.CrawlBudget.report()

    send_json(conn, 200, %{
      "day" => AmicStore.CrawlBudget.today() |> Date.to_iso8601(),
      "hosts" => Enum.map(rows, &budget_row/1)
    })
  end

  get "/v1/budgets/:host" do
    host = URI.decode(host)

    send_json(
      conn,
      200,
      host |> AmicStore.CrawlBudget.status() |> budget_row()
    )
  end

  defp budget_row(row) do
    %{
      "host" => row.host,
      "used" => row.used,
      "limit" => row.limit,
      "remaining" => row.remaining,
      "exhausted" => row.exhausted
    }
  end

  # Echo-chamber-breaking suggestions. A separate endpoint rather than a mode on
  # /v1/suggestions, because bridges are the inverse objective: they reward
  # dissimilarity where ordinary suggestions reward similarity, and mixing them
  # would weaken both.
  post "/v1/bridges" do
    with {:ok, body, conn} <- read_body(conn),
         {:ok, decoded} <- decode(body),
         {:ok, request} <- Request.from_map(decoded) do
      case load_or_error(request.person_of_interest) do
        {:ok, graph} ->
          results =
            AmicCore.Bridge.suggest(graph, request.person_of_interest,
              limit: request.limit,
              langs: request.languages
            )

          collection =
            AmicCore.Suggestion.new(request.person_of_interest, results,
              aggregator: aggregator_id()
            )

          send_json(conn, 200, Suggestion.to_map(collection))

        {:error, :person_of_interest_not_found} ->
          send_error(conn, 404, "not_found", "That actor is not in the index.")
      end
    else
      {:error, :invalid_json} ->
        send_error(conn, 400, "invalid_json", "Request body is not valid JSON.")

      {:error, :missing_type} ->
        send_error(conn, 400, "missing_type", "Body must be an amic:SuggestionRequest.")

      {:error, {:unexpected_type, type}} ->
        send_error(conn, 400, "unexpected_type", "Expected amic:SuggestionRequest, got #{type}.")

      {:error, :missing_person_of_interest} ->
        send_error(conn, 400, "missing_person_of_interest", "personOfInterest is required.")

      {:error, :invalid_person_of_interest} ->
        send_error(conn, 400, "invalid_person_of_interest", "personOfInterest must be a string.")
    end
  end

  # Reciprocity: accounts that already follow the person of interest, which they
  # do not follow back. The interest is already expressed, so this is the
  # cheapest and highest-conversion suggestion type — and it needs no graph walk.
  post "/v1/reciprocal" do
    with {:ok, body, conn} <- read_body(conn),
         {:ok, decoded} <- decode(body),
         {:ok, request} <- Request.from_map(decoded) do
      case load_or_error(request.person_of_interest) do
        {:ok, graph} ->
          results =
            AmicCore.Reciprocity.suggest(graph, request.person_of_interest,
              limit: request.limit,
              langs: request.languages
            )

          collection =
            AmicCore.Suggestion.new(request.person_of_interest, results,
              aggregator: aggregator_id()
            )

          send_json(conn, 200, Suggestion.to_map(collection))

        {:error, :person_of_interest_not_found} ->
          send_error(conn, 404, "not_found", "That actor is not in the index.")
      end
    else
      {:error, :invalid_json} ->
        send_error(conn, 400, "invalid_json", "Request body is not valid JSON.")

      {:error, :missing_type} ->
        send_error(conn, 400, "missing_type", "Body must be an amic:SuggestionRequest.")

      {:error, {:unexpected_type, type}} ->
        send_error(conn, 400, "unexpected_type", "Expected amic:SuggestionRequest, got #{type}.")

      {:error, :missing_person_of_interest} ->
        send_error(conn, 400, "missing_person_of_interest", "personOfInterest is required.")

      {:error, :invalid_person_of_interest} ->
        send_error(conn, 400, "invalid_person_of_interest", "personOfInterest must be a string.")
    end
  end

  # "Why isn't Bob in my suggestions?" The ranking code already knows the answer
  # and currently discards it; this recovers it.
  #
  # A GET rather than a POST: it is a read-only question about a specific actor,
  # and putting it in the path makes it shareable and cacheable.
  get "/v1/why-not/:ap_id/:actor" do
    ap_id = URI.decode(ap_id)
    actor = URI.decode(actor)
    langs = query_langs(conn)

    case load_or_error(ap_id) do
      {:ok, graph} ->
        candidates =
          case AmicCore.Rank.Walk.rank(graph, ap_id, limit: 200, langs: langs) do
            {:ok, c} -> c
            _ -> []
          end

        explanation =
          AmicCore.Explain.why_not(graph, ap_id, actor,
            langs: langs,
            candidates: candidates,
            limit: 200
          )

        send_json(conn, 200, %{
          "personOfInterest" => ap_id,
          "actor" => actor,
          "suggested" => explanation.suggested?,
          "reason" => explanation.reason && to_string(explanation.reason),
          "message" => explanation.message
        })

      {:error, :person_of_interest_not_found} ->
        send_error(conn, 404, "not_found", "That actor is not in the index.")
    end
  end

  defp query_langs(conn) do
    case Plug.Conn.fetch_query_params(conn).query_params do
      %{"langs" => langs} when is_binary(langs) ->
        langs |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

      _ ->
        []
    end
  end

  # Federated Amic: publish our aggregate summary so peer aggregators can learn
  # from a corpus larger than their own. Actor ids and edges never cross this
  # boundary — only topic and language distributions, with hosts below the
  # k-anonymity floor bucketed into "other".
  get "/v1/summary" do
    summary =
      AmicApi.Peer.ours(aggregator: aggregator_id())
      |> AmicCore.Summary.to_map()

    send_json(conn, 200, summary)
  end

  match _ do
    send_error(conn, 404, "not_found", "No such endpoint.")
  end

  # --- helpers --------------------------------------------------------------

  defp fetch_actor(%{"actor" => actor}) when is_binary(actor) and actor != "", do: {:ok, actor}
  defp fetch_actor(_), do: {:error, :missing_actor}

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      {:ok, _} -> {:error, :invalid_json}
      {:error, _} -> {:error, :invalid_json}
    end
  end

  defp send_json(conn, status, body) do
    conn
    |> Plug.Conn.send_resp(status, Jason.encode!(body))
  end

  defp send_error(conn, status, code, message) do
    send_json(conn, status, %{"error" => code, "message" => message})
  end

  @doc """
  The `amic:Aggregator` actor document defined by FEP-7e9f.
  """
  @spec actor_document() :: map()
  def actor_document do
    id = aggregator_id()

    %{
      "@context" => [
        "https://www.w3.org/ns/activitystreams",
        "https://w3id.org/fep/7e9f"
      ],
      "id" => id,
      "type" => "amic:Aggregator",
      "preferredUsername" => "amic",
      "name" => "Amic",
      "summary" => "<p>Federated subscription suggestions.</p>",
      "inbox" => id <> "/inbox",
      "outbox" => id <> "/outbox",
      "followers" => id <> "/followers",
      "amic:queryEndpoint" => id <> "/v1/suggestions",
      "amic:supportedLanguages" => AmicNlp.Language.languages(),
      "amic:supportedSubjects" => AmicNlp.Topic.topics(),
      "amic:vocabularyRevision" => 1
    }
    |> put_public_key(id)
  end

  # Remote instances need our public key to verify deliveries, so it is
  # advertised whenever one is configured.
  defp put_public_key(doc, id) do
    case Inbox.public_key_pem() do
      nil ->
        doc

      pem ->
        Map.put(doc, "publicKey", %{
          "id" => id <> "#main-key",
          "owner" => id,
          "publicKeyPem" => pem
        })
    end
  end
end
