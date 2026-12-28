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

  alias AmicApi.{
    AccountHandlers,
    ActorId,
    AutoCrawl,
    Delivery,
    Discovery,
    GraphCache,
    Inbox,
    Suggestions
  }

  alias AmicApi.Plugs.{Authorize, Session, Throttle, VerifySignature}
  alias AmicCore.{Request, Suggestion}

  plug(Plug.Static,
    at: "/static",
    from: {:amic_api, "priv/static"},
    only: ~W(
      favicon.ico
      favicon-16x16.png
      favicon-32x32.png
      favicon-48x48.png
      apple-touch-icon.png
      android-chrome-192x192.png
      android-chrome-512x512.png
      logo-64.png
      logo-128.png
      logo-256.png
      og-card.png
      og-square.png
      site.webmanifest
    ),
    headers: %{"cache-control" => "public, max-age=86400"}
  )

  plug(:match)
  plug(Session)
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

  # Suggestions are cached on the request's identity: the same person, languages,
  # subjects and limit produce the same answer within the window.
  defp cached_suggestions(request) do
    langs = request.languages |> Enum.map(&String.downcase/1) |> Enum.uniq() |> Enum.sort()
    subjects = request.subjects |> Enum.map(&String.downcase/1) |> Enum.uniq() |> Enum.sort()

    key = {:suggestions, request.person_of_interest, langs, subjects, request.limit}

    GraphCache.fetch(key, fn ->
      Suggestions.for_request(request, aggregator: aggregator_id())
    end)
  end

  defp put_json_content_type(conn, _opts) do
    Plug.Conn.put_resp_content_type(conn, "application/activity+json")
  end

  defp with_login_and_throttle(conn, scope, opts \\ [], fun) do
    conn = Throttle.call(conn, Throttle.init(scope: scope))

    if conn.halted do
      conn
    else
      case Session.require_user(conn) do
        {:ok, user, session} ->
          fun.(conn, user, session)

        {:error, :unauthorized} ->
          case Keyword.get(opts, :on_unauthorized) do
            :redirect_login ->
              location = "/login?return_to=" <> URI.encode_www_form(conn.request_path)

              conn
              |> put_resp_header("location", location)
              |> send_resp(302, "")

            _ ->
              conn
              |> Plug.Conn.put_resp_content_type("application/json")
              |> send_error(401, "unauthorized", "Sign in required.")
          end
      end
    end
  end

  defp db_ready? do
    match?({:ok, _}, Ecto.Adapters.SQL.query(AmicStore.Repo, "SELECT 1", [], timeout: 2_000))
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  get "/health" do
    send_json(conn, 200, %{"status" => "ok", "service" => "amic"})
  end

  get "/favicon.ico" do
    send_static_asset(conn, "favicon.ico", "image/x-icon")
  end

  get "/apple-touch-icon.png" do
    send_static_asset(conn, "apple-touch-icon.png", "image/png")
  end

  get "/site.webmanifest" do
    send_static_asset(conn, "site.webmanifest", "application/manifest+json")
  end

  get "/ready" do
    if db_ready?() do
      send_json(conn, 200, %{"status" => "ok", "service" => "amic"})
    else
      send_json(conn, 503, %{"status" => "unavailable", "service" => "amic"})
    end
  end

  # Actor lookup for the GUI: turn a handle into an ActivityPub id.
  #
  # Unauthenticated on purpose — it returns only what is already public in the
  # index (id, username, host) and lets a person find themselves before they
  # sign anything.
  get "/v1/search" do
    params = Plug.Conn.fetch_query_params(conn).query_params
    query = params["q"] || ""
    limit = parse_limit(params["limit"])

    send_json(conn, 200, %{
      "query" => query,
      "actors" => AmicApi.Search.actors(query, limit: limit)
    })
  end

  get "/actor" do
    conn = Throttle.call(conn, Throttle.init(scope: :fep_844e))

    if conn.halted do
      conn
    else
      case Session.require_user(conn) do
        {:ok, _user, _session} ->
          conn
          |> put_resp_header("cache-control", "private, no-store")
          |> put_resp_header("vary", "cookie")
          |> send_json(200, actor_document(include_fep_844e: true))

        {:error, :unauthorized} ->
          conn
          |> put_resp_header("vary", "cookie")
          |> send_json(200, actor_document(include_fep_844e: false))
      end
    end
  end

  get "/.well-known/webfinger" do
    params = Plug.Conn.fetch_query_params(conn).query_params
    resource = params["resource"]
    id = aggregator_id()
    uri = URI.parse(id)
    expected = "acct:amic@#{uri.host}"

    cond do
      resource in [expected, id] ->
        conn
        |> Plug.Conn.put_resp_content_type("application/jrd+json")
        |> send_json(200, %{
          "subject" => expected,
          "links" => [
            %{
              "rel" => "self",
              "type" => "application/activity+json",
              "href" => id
            }
          ]
        })

      match?({:ok, _}, AccountHandlers.resolve_webfinger(resource)) ->
        {:ok, doc} = AccountHandlers.resolve_webfinger(resource)

        conn
        |> Plug.Conn.put_resp_content_type("application/jrd+json")
        |> send_json(200, doc)

      true ->
        send_error(conn, 404, "not_found", "Resource not found.")
    end
  end

  get "/.well-known/nodeinfo" do
    with_login_and_throttle(conn, :nodeinfo, fn conn, _user, _session ->
      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> put_resp_header("cache-control", "private, max-age=300")
      |> put_resp_header("vary", "cookie")
      |> send_json(200, Discovery.nodeinfo_links())
    end)
  end

  get "/nodeinfo/2.1" do
    with_login_and_throttle(conn, :nodeinfo, fn conn, _user, _session ->
      conn
      |> Plug.Conn.put_resp_header(
        "content-type",
        ~s(application/json; profile="#{Discovery.nodeinfo_schema_2_1()}#"; charset=utf-8)
      )
      |> put_resp_header("cache-control", "private, max-age=300")
      |> put_resp_header("vary", "cookie")
      |> send_json(200, Discovery.nodeinfo_2_1())
    end)
  end

  get "/actor/outbox" do
    send_ordered_collection(conn, aggregator_id() <> "/outbox")
  end

  get "/outbox" do
    send_ordered_collection(conn, aggregator_id() <> "/outbox")
  end

  get "/actor/followers" do
    send_ordered_collection(conn, aggregator_id() <> "/followers")
  end

  get "/followers" do
    send_ordered_collection(conn, aggregator_id() <> "/followers")
  end

  defp send_ordered_collection(conn, id) do
    send_json(conn, 200, %{
      "@context" => "https://www.w3.org/ns/activitystreams",
      "id" => id,
      "type" => "OrderedCollection",
      "totalItems" => 0,
      "orderedItems" => []
    })
  end

  post "/v1/suggestions" do
    conn =
      VerifySignature.call(
        conn,
        VerifySignature.init(Keyword.put_new(verify_opts(), :required, false))
      )

    if conn.halted do
      conn
    else
      handle_suggestions(conn)
    end
  end

  defp handle_suggestions(conn) do
    with {:ok, body, conn} <- fetch_raw_or_read_body(conn) do
      do_handle_suggestions(conn, body)
    end
  end

  defp do_handle_suggestions(conn, body) do
    with {:ok, decoded} <- decode(body),
         {:ok, request} <- Request.from_map(decoded),
         canonical_poi <- ActorId.resolve_id(request.person_of_interest),
         request <- %{request | person_of_interest: canonical_poi},
         signer <- Authorize.effective_signer(conn, request.person_of_interest),
         :ok <- Authorize.authorize(signer, request.person_of_interest),
         {:ok, collection} <- cached_suggestions(request) do
      cache_scope = if conn.assigns[:signed], do: "private", else: "public"

      conn
      |> put_resp_header("cache-control", "#{cache_scope}, max-age=#{GraphCache.ttl_seconds()}")
      |> send_json(200, Suggestion.to_map(collection))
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

      {:error, :missing_signature} ->
        send_error(
          conn,
          401,
          "missing_signature",
          "That actor is not discoverable; an HTTP Signature from that actor is required."
        )

      {:error, :not_discoverable} ->
        send_error(
          conn,
          403,
          "not_discoverable",
          "That actor is not discoverable, so suggestions may not be requested for them."
        )

      {:error, :unknown_actor} ->
        maybe_queue_or_404(conn, body)

      {:error, :person_of_interest_not_found} ->
        maybe_queue_or_404(conn, body)

      {:error, {:unknown_seed, _}} ->
        send_error(conn, 404, "not_found", "That actor is not in the index.")

      {:error, reason} ->
        Logger.error("amic: suggestion request failed: #{inspect(reason)}")
        send_error(conn, 500, "internal_error", "Could not generate suggestions.")
    end
  end

  defp fetch_raw_or_read_body(conn) do
    case conn.assigns[:raw_body] do
      nil -> read_body(conn)
      body -> {:ok, body, conn}
    end
  end

  defp maybe_queue_or_404(conn, body) do
    poi =
      case decode(body) do
        {:ok, %{"personOfInterest" => id}} when is_binary(id) -> id
        _ -> nil
      end

    case AutoCrawl.maybe_enqueue(poi) do
      {:queued, actor} ->
        send_json(conn, 202, %{
          "status" => "crawl_queued",
          "actor" => actor,
          "message" =>
            "That actor is not in the index yet. A polite crawl has been queued — try again in an hour."
        })

      :skipped ->
        send_error(conn, 404, "not_found", "That actor is not in the index.")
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

  # The spec's REQUIRED delivery path. Mounted at both `/inbox` and
  # `/actor/inbox` (which the actor document advertises).
  post "/inbox" do
    dispatch_inbox(conn)
  end

  post "/actor/inbox" do
    dispatch_inbox(conn)
  end

  defp dispatch_inbox(conn) do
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
    Application.get_env(:amic_api, :inbox_opts, deliver: &Delivery.enqueue/2)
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
      "day" => Date.to_iso8601(AmicStore.CrawlBudget.today()),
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
      poi = ActorId.resolve_id(request.person_of_interest)

      case load_or_error(poi) do
        {:ok, graph} ->
          results =
            AmicCore.Bridge.suggest(graph, poi,
              limit: request.limit,
              langs: request.languages
            )

          collection =
            AmicCore.Suggestion.new(poi, results, aggregator: aggregator_id())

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
      poi = ActorId.resolve_id(request.person_of_interest)

      case load_or_error(poi) do
        {:ok, graph} ->
          results =
            AmicCore.Reciprocity.suggest(graph, poi,
              limit: request.limit,
              langs: request.languages
            )

          collection =
            AmicCore.Suggestion.new(poi, results, aggregator: aggregator_id())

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
    ap_id = ap_id |> URI.decode() |> ActorId.resolve_id()
    actor = actor |> URI.decode() |> ActorId.resolve_id()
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
        parse_langs(langs)

      _ ->
        []
    end
  end

  # Federated Amic: publish our aggregate summary so peer aggregators can learn
  # from a corpus larger than their own. Actor ids and edges never cross this
  # boundary — only topic and language distributions, with hosts below the
  # k-anonymity floor bucketed into "other".
  get "/v1/summary" do
    {:ok, summary} =
      GraphCache.fetch({:summary, aggregator_id()}, fn ->
        {:ok, AmicCore.Summary.to_map(AmicApi.Peer.ours(aggregator: aggregator_id()))}
      end)

    conn
    |> put_resp_header("cache-control", "public, max-age=#{GraphCache.ttl_seconds()}")
    |> send_json(200, summary)
  end

  # The web GUI. Served as one self-contained page: no build step, no bundler,
  # so deploying Amic stays `mix run --no-halt`.
  get "/" do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, AmicApi.Web.Page.html())
  end

  get "/docs" do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, AmicApi.Web.Docs.overview_html())
  end

  get "/docs/gui" do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, AmicApi.Web.Docs.gui_html())
  end

  get "/docs/http-api" do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, AmicApi.Web.Docs.http_api_html())
  end

  get "/docs/activitypub" do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, AmicApi.Web.Docs.activitypub_html())
  end

  get "/docs/fediverse-guide" do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, AmicApi.Web.Docs.fediverse_guide_html())
  end

  get "/swagger" do
    with_login_and_throttle(conn, :openapi, [on_unauthorized: :redirect_login], fn conn,
                                                                                   _user,
                                                                                   _session ->
      conn
      |> put_resp_content_type("text/html")
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("vary", "cookie")
      |> send_resp(200, AmicApi.Web.Swagger.html())
    end)
  end

  get "/docs/swagger" do
    with_login_and_throttle(conn, :openapi, [on_unauthorized: :redirect_login], fn conn,
                                                                                   _user,
                                                                                   _session ->
      conn
      |> put_resp_content_type("text/html")
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("vary", "cookie")
      |> send_resp(200, AmicApi.Web.Swagger.html())
    end)
  end

  get "/openapi.json" do
    with_login_and_throttle(conn, :openapi, fn conn, _user, _session ->
      conn
      |> put_resp_content_type("application/json")
      |> put_resp_header("cache-control", "private, max-age=300")
      |> put_resp_header("vary", "cookie")
      |> send_resp(200, AmicApi.OpenApi.json())
    end)
  end

  get "/login" do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, AmicApi.Web.Pages.login_html())
  end

  get "/register" do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, AmicApi.Web.Pages.register_html())
  end

  get "/account" do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, AmicApi.Web.Pages.account_html())
  end

  get "/admin" do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, AmicApi.Web.Pages.admin_html())
  end

  # Local Fediverse accounts, authentication, personal history, and admin API.
  post "/v1/auth/register" do
    AccountHandlers.register(conn)
  end

  post "/v1/auth/login" do
    AccountHandlers.login(conn)
  end

  post "/v1/auth/logout" do
    AccountHandlers.logout(conn)
  end

  post "/v1/auth/fediverse/start" do
    AccountHandlers.fediverse_oauth_start(conn)
  end

  get "/v1/auth/fediverse/callback" do
    AccountHandlers.fediverse_oauth_callback(conn)
  end

  get "/v1/me" do
    AccountHandlers.me(conn)
  end

  patch "/v1/me" do
    AccountHandlers.update_me(conn)
  end

  get "/v1/me/history" do
    AccountHandlers.list_history(conn)
  end

  post "/v1/me/history" do
    AccountHandlers.add_history(conn)
  end

  post "/v1/me/bookmarks" do
    AccountHandlers.add_history(conn, "bookmark")
  end

  delete "/v1/me/history/:id" do
    AccountHandlers.delete_history_item(conn, id)
  end

  delete "/v1/me/history" do
    AccountHandlers.clear_history(conn)
  end

  post "/v1/me/follow" do
    AccountHandlers.follow_remote(conn)
  end

  delete "/v1/me/follow" do
    AccountHandlers.unfollow_remote(conn)
  end

  # Approved suggestions: the local list of suggestions a signed-in user has
  # accepted, kept so it can be exported and loaded on another server. Nothing
  # is federated — approving is a curation decision, not a follow.
  get "/v1/me/approved" do
    AccountHandlers.list_approved(conn)
  end

  post "/v1/me/approved" do
    AccountHandlers.approve_suggestion(conn)
  end

  delete "/v1/me/approved" do
    AccountHandlers.unapprove_suggestion(conn)
  end

  # A note is the user's own reminder about why they approved someone. Never
  # published, never federated — it travels with the export and nothing else.
  patch "/v1/me/approved/note" do
    AccountHandlers.set_approved_note(conn)
  end

  # Merge an exported approved-suggestions document into the list. Merging, not
  # replacing: an import never removes an approval made on this server.
  post "/v1/me/approved/import" do
    AccountHandlers.import_approved(conn)
  end

  post "/v1/me/notes" do
    AccountHandlers.publish_note(conn)
  end

  post "/v1/me/sync" do
    AccountHandlers.sync_self_import(conn)
  end

  delete "/v1/me/sync" do
    AccountHandlers.disable_self_import(conn)
  end

  get "/v1/admin/overview" do
    AccountHandlers.admin_overview(conn)
  end

  post "/v1/admin/users/:id/approve" do
    AccountHandlers.admin_user_action(conn, id, :approve)
  end

  post "/v1/admin/users/:id/reject" do
    AccountHandlers.admin_user_action(conn, id, :reject)
  end

  post "/v1/admin/users/:id/suspend" do
    AccountHandlers.admin_user_action(conn, id, :suspend)
  end

  post "/v1/admin/invites" do
    AccountHandlers.admin_create_invite(conn)
  end

  delete "/v1/admin/invites/:id" do
    AccountHandlers.admin_revoke_invite(conn, id)
  end

  post "/v1/admin/crawl/seeds" do
    AccountHandlers.admin_enqueue_seeds(conn)
  end

  # Explicit crawl request from API or GUI: queues a polite crawl (prepending
  # newly discovered posts & follows to preserved content) while enforcing SSRF,
  # opt-outs, daily host budgets, and 5-minute Oban deduplication.
  post "/v1/crawl" do
    with {:ok, body, conn} <- read_body(conn),
         {:ok, decoded} <- decode(body) do
      raw = decoded["actor"] || decoded["url"] || ""

      crawl_opts =
        Keyword.merge(
          [enabled: true, unique_seconds: 300],
          Application.get_env(:amic_api, :crawl_request_opts, [])
        )

      case AutoCrawl.maybe_enqueue(raw, crawl_opts) do
        {:queued, actor} ->
          send_json(conn, 202, %{
            "status" => "crawl_queued",
            "actor" => actor,
            "message" =>
              "A polite crawl has been queued — new posts and follows will be added to the index."
          })

        :skipped ->
          send_error(
            conn,
            422,
            "crawl_skipped",
            "Could not queue crawl (invalid URL, opted out, or host daily budget exhausted)."
          )
      end
    else
      {:error, :invalid_json} ->
        send_error(conn, 400, "invalid_json", "Request body is not valid JSON.")
    end
  end

  # Per-user ActivityPub actor endpoints.
  get "/users/:username" do
    AccountHandlers.serve_user_actor(conn, username)
  end

  post "/users/:username/inbox" do
    AccountHandlers.handle_user_inbox(conn, username, verify_opts())
  end

  get "/users/:username/outbox" do
    AccountHandlers.serve_user_outbox(conn, username)
  end

  get "/users/:username/followers" do
    AccountHandlers.serve_user_followers(conn, username)
  end

  get "/users/:username/following" do
    AccountHandlers.serve_user_following(conn, username)
  end

  get "/users/:username/statuses/:status_id" do
    AccountHandlers.serve_user_note(conn, username, status_id)
  end

  # A graph request: the neighbourhood around one actor, plus their suggestions,
  # in a shape a browser can render.
  #
  # Authorised by Fediverse identity: the caller signs with their actor's key,
  # and may see their own graph, or anyone's who is `discoverable: true`. Amic
  # keeps no accounts and no passwords — the Fediverse already has an identity
  # system, and this reuses it.
  #
  # Rate limited to once per hour per actor. A caller who asks twice in a minute
  # wants an answer now, so the second is rejected with the time remaining rather
  # than queued — "come back in 47 minutes" is more useful than silence.
  get "/v1/graph/:ap_id" do
    conn = Authorize.call(conn, Authorize.init(authorize_opts()))

    if conn.halted do
      conn
    else
      handle_graph(conn, conn.assigns[:authorized_actor] || ActorId.resolve_id(URI.decode(ap_id)))
    end
  end

  defp handle_graph(conn, ap_id) do
    params = Plug.Conn.fetch_query_params(conn).query_params
    key = graph_cache_key(ap_id, params)

    case GraphCache.lookup(key) do
      {:ok, {:ok, payload}} ->
        send_graph_ok(conn, ap_id, params, payload)

      _ ->
        case AmicApi.HourlyLimit.acquire(ap_id) do
          {:error, :rate_limited, retry_after} ->
            conn
            |> put_resp_header("retry-after", to_string(retry_after))
            |> send_error(
              429,
              "rate_limited",
              "This graph was requested recently. Try again in #{format_wait(retry_after)}."
            )

          :ok ->
            case cached_graph(ap_id, params) do
              {:ok, payload} ->
                send_graph_ok(conn, ap_id, params, payload)

              {:error, :not_found} ->
                send_error(conn, 404, "not_found", "That actor is not in the index.")

              {:error, reason} ->
                Logger.error("amic: graph request failed: #{inspect(reason)}")
                send_error(conn, 500, "internal_error", "Could not build the graph.")
            end
        end
    end
  end

  defp send_graph_ok(conn, ap_id, params, payload) do
    AccountHandlers.maybe_record_graph_history(conn, ap_id, %{
      "langs" => params["langs"] || "",
      "limit" => parse_limit(params["limit"])
    })

    conn
    |> put_resp_header(
      "cache-control",
      "private, max-age=#{AmicApi.GraphCache.ttl_seconds()}"
    )
    |> send_json(200, payload)
  end

  defp authorize_opts do
    Application.get_env(:amic_api, :authorize_opts, [])
  end

  # Hourly-cached: the underlying data changes slowly, so a thousand requests
  # cost one load rather than a thousand.
  #
  # The cache key includes the query options, so a request with different
  # languages is not served a payload built for another.
  defp graph_cache_key(ap_id, params) do
    {:graph, ap_id, parse_limit(params["limit"]), parse_langs(params["langs"])}
  end

  defp cached_graph(ap_id, params) do
    limit = parse_limit(params["limit"])
    langs = parse_langs(params["langs"])

    AmicApi.GraphCache.fetch({:graph, ap_id, limit, langs}, fn ->
      AmicApi.PublicGraph.build(ap_id, limit: limit, langs: langs)
    end)
  end

  defp parse_limit(nil), do: 20

  defp parse_limit(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} when n > 0 -> min(n, 100)
      _ -> 20
    end
  end

  defp parse_limit(_), do: 20

  defp parse_langs(nil), do: []

  defp parse_langs(value) when is_binary(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp parse_langs(_), do: []

  defp format_wait(seconds) when is_integer(seconds) and seconds <= 1, do: "1 second"
  defp format_wait(seconds) when is_integer(seconds) and seconds < 60, do: "#{seconds} seconds"

  defp format_wait(seconds) when is_integer(seconds) and seconds < 3_600 do
    case ceil(seconds / 60) do
      1 -> "1 minute"
      60 -> "1 hour"
      minutes -> "#{minutes} minutes"
    end
  end

  defp format_wait(seconds) when is_integer(seconds) do
    case ceil(seconds / 3_600) do
      1 -> "1 hour"
      hours -> "#{hours} hours"
    end
  end

  get "/:at_user" do
    case at_user do
      "@" <> username when username != "" ->
        AccountHandlers.serve_user_actor(conn, username)

      _ ->
        send_error(conn, 404, "not_found", "No such endpoint.")
    end
  end

  match _ do
    send_error(conn, 404, "not_found", "No such endpoint.")
  end

  # --- helpers --------------------------------------------------------------

  defp fetch_actor(%{"actor" => <<_::utf8, _::binary>> = actor}), do: {:ok, actor}
  defp fetch_actor(_), do: {:error, :missing_actor}

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, %{} = decoded} -> {:ok, decoded}
      {:ok, _} -> {:error, :invalid_json}
      {:error, _} -> {:error, :invalid_json}
    end
  end

  defp send_json(conn, status, body) do
    Plug.Conn.send_resp(conn, status, Jason.encode!(body))
  end

  defp send_error(conn, status, code, message) do
    send_json(conn, status, %{"error" => code, "message" => message})
  end

  defp send_static_asset(conn, filename, content_type) do
    path = Path.join(Application.app_dir(:amic_api, "priv/static"), filename)

    case File.read(path) do
      {:ok, data} ->
        conn
        |> Plug.Conn.put_resp_content_type(content_type)
        |> Plug.Conn.put_resp_header("cache-control", "public, max-age=86400")
        |> Plug.Conn.send_resp(200, data)

      {:error, _} ->
        send_error(conn, 404, "not_found", "Asset not found.")
    end
  end

  @doc """
  The `amic:Aggregator` actor document defined by FEP-7e9f.

  Pass `include_fep_844e: true` to attach FEP-844e capability discovery
  (`@context` `implements` term and `generator.implements`). Defaults to
  `false` so capability metadata is only served to authenticated callers.
  """
  @spec actor_document(keyword()) :: map()
  def actor_document(opts \\ []) do
    id = aggregator_id()
    include_fep_844e? = Keyword.get(opts, :include_fep_844e, false)

    context =
      if include_fep_844e? do
        [
          "https://www.w3.org/ns/activitystreams",
          "https://w3id.org/security/v1",
          "https://w3id.org/fep/7e9f",
          Discovery.fep_844e_context()
        ]
      else
        [
          "https://www.w3.org/ns/activitystreams",
          "https://w3id.org/security/v1",
          "https://w3id.org/fep/7e9f"
        ]
      end

    base = %{
      "@context" => context,
      "id" => id,
      "type" => ["Service", "amic:Aggregator"],
      "preferredUsername" => "amic",
      "name" => "Amic",
      "summary" => "<p>Federated subscription suggestions.</p>",
      "inbox" => id <> "/inbox",
      "outbox" => id <> "/outbox",
      "followers" => id <> "/followers",
      "amic:queryEndpoint" => base_origin(id) <> "/v1/suggestions",
      "amic:supportedLanguages" => AmicNlp.Language.languages(),
      "amic:supportedSubjects" => AmicNlp.Topic.topics(),
      "amic:vocabularyRevision" => 1
    }

    doc =
      if include_fep_844e?,
        do: Map.put(base, "generator", Discovery.fep_844e_generator()),
        else: base

    put_public_key(doc, id)
  end

  defp base_origin(id) do
    case URI.parse(id) do
      %URI{scheme: scheme, host: host, port: port}
      when is_binary(scheme) and is_binary(host) ->
        default_port = if scheme == "https", do: 443, else: 80

        if port && port != default_port do
          "#{scheme}://#{host}:#{port}"
        else
          "#{scheme}://#{host}"
        end

      _ ->
        id
    end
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
