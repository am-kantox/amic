defmodule AmicApi.OpenApi do
  @moduledoc """
  OpenAPI 3.0.3 specification generator for Amic's HTTP and ActivityPub surface.

  Produces a complete, machine-readable specification intended for third-party
  Fediverse clients, SDK generators, and interactive exploration at `/swagger`
  and `/openapi.json`.

  The `servers` entry is derived dynamically from `AmicApi.Web.Meta.public_origin/0`
  so copy-pasted examples and Swagger UI "Try it out" requests target the
  running node automatically.
  """

  alias AmicApi.OpenApi.{Paths, Schemas}
  alias AmicApi.Web.Meta

  @api_version "0.1.0"

  @doc """
  Build the full OpenAPI 3.0.3 specification as an Elixir map.

  ## Options

    * `:origin` — override the server base URL (defaults to `AmicApi.Web.Meta.public_origin/0`)
  """
  @spec spec(keyword()) :: map()
  def spec(opts \\ []) do
    origin = Keyword.get_lazy(opts, :origin, &Meta.public_origin/0)

    %{
      "openapi" => "3.0.3",
      "info" => info(),
      "externalDocs" => %{
        "description" => "FEP-7e9f specification and interactive guides",
        "url" => origin <> "/docs"
      },
      "servers" => [
        %{
          "url" => origin,
          "description" => "This Amic node"
        }
      ],
      "tags" => tags(),
      "paths" => Paths.all(),
      "components" => Schemas.components()
    }
  end

  @doc """
  Encode the OpenAPI 3.0.3 specification as JSON.

  Pass `pretty: true` for human-readable formatted output (used when exporting
  `docs/openapi.json`).
  """
  @spec json(keyword()) :: String.t()
  def json(opts \\ []) do
    pretty? = Keyword.get(opts, :pretty, false)
    Jason.encode!(spec(opts), pretty: pretty?)
  end

  defp info do
    %{
      "title" => "Amic HTTP & ActivityPub API",
      "version" => @api_version,
      "summary" => "Federated subscription suggestions (FEP-7e9f) for the Fediverse",
      "description" => api_description(),
      "contact" => %{
        "name" => "Amic Contributors",
        "url" => "https://codeberg.org/amic/amic"
      },
      "license" => %{
        "name" => "CC0 1.0 / MIT",
        "url" => "https://codeberg.org/amic/amic"
      }
    }
  end

  defp api_description do
    """
    **Amic** (*Catalan for "friend"*) builds a graph of publicly addressable ActivityPub
    subscriptions, languages, and subject matter to answer: *"Who should this actor
    subscribe to next, and why?"*

    This OpenAPI document covers the entire HTTP surface of an Amic node so third-party
    clients, bots, and Fediverse apps can integrate without reverse-engineering endpoints.

    ---

    ### Content Types

    JSON endpoints default to `Content-Type: application/activity+json; charset=utf-8`
    (with `application/jrd+json` on WebFinger and `application/json` on `/openapi.json`).
    Clients may send `Content-Type: application/json` or `application/activity+json` on
    request bodies.

    ### Actor Identifiers & URL Encoding

    Most endpoints that accept an actor identifier (`personOfInterest`, `actor`, `:ap_id`)
    accept any of:
    - Full ActivityPub actor URI: `https://mastodon.example/users/alice`
    - Fediverse handle with leading `@`: `@alice@mastodon.example`
    - Bare Fediverse handle: `alice@mastodon.example`

    When passing an actor URI in a URL path segment (such as `/v1/graph/{ap_id}`,
    `/v1/optout/{ap_id}`, or `/v1/why-not/{ap_id}/{actor}`), **percent-encode** the URI
    (for example `https%3A%2F%2Fmastodon.example%2Fusers%2Falice`).

    ### Authentication Models

    1. **Unauthenticated (public)** — Read-only endpoints (`/health`, `/ready`, `/actor`,
       `/.well-known/webfinger`, `/v1/search`, `/v1/budgets`, `/v1/summary`, `/v1/optout/{ap_id}`)
       and suggestion/graph queries for actors marked `discoverable: true`.
    2. **HTTP Signatures (`rsa-sha256`)** — Required for ActivityPub inbox delivery
       (`/actor/inbox`, `/users/{username}/inbox`), `POST /v1/optout`, and requesting
       suggestions or graphs for `discoverable: false` actors.
       - Requests with a body (`POST`, `PUT`, `PATCH`) **must** sign `(request-target)`,
         `host`, `date`, and `digest` (`SHA-256=<base64>`).
       - `GET` requests **must** sign `(request-target)`, `host`, and `date`.
       - `Date` must be valid RFC 1123 UTC within ±300 seconds of server time (replay protection).
       - `keyId` is resolved to the remote actor's public key and cached.
    3. **Session Cookie + CSRF Token** — Used by local/OAuth-authenticated web and mobile
       clients for `/v1/me/*` and `/v1/admin/*`.
       - `POST /v1/auth/login`, `POST /v1/auth/register` (with invite), and Fediverse OAuth
         set an `HttpOnly`, `SameSite=Lax` cookie named `amic_session`.
       - Every state-changing request (`POST`, `PATCH`, `DELETE`) under `/v1/me/*`,
         `/v1/admin/*`, and `/v1/auth/logout` **must** include `X-CSRF-Token` matching
         the `csrf_token` returned by `/v1/auth/login` or `GET /v1/me`.

    ### Rate Limiting, Caching & Auto-Crawl

    - `GET /v1/graph/{ap_id}` is rate-limited to **once per hour per actor** on cache misses.
      Subsequent uncached requests return `429 Too Many Requests` with a `Retry-After` header
      (in seconds). Cached responses include `Cache-Control: private, max-age=3600`.
    - `POST /v1/suggestions` caches responses and returns `Cache-Control: public|private, max-age=3600`.
    - When `POST /v1/suggestions` or `GET /v1/graph/{ap_id}` is called for an actor not yet
      in the index and auto-crawl is enabled, Amic returns `202 Accepted` with
      `status: "crawl_queued"` instead of `404`.

    ### Standard Error Format

    Every `4xx` / `5xx` error returns a JSON object with a stable machine-readable `error`
    code and a human-readable `message`:

    ```json
    {
      "error": "not_found",
      "message": "That actor is not in the index."
    }
    ```
    """
  end

  defp tags do
    [
      %{
        "name" => "Health & Discovery",
        "description" =>
          "Liveness/readiness probes, OpenAPI spec, WebFinger, and the `amic:Aggregator` ActivityPub actor."
      },
      %{
        "name" => "Suggestions & Search",
        "description" =>
          "FEP-7e9f subscription suggestions, echo-chamber bridges, reciprocal followers, why-not explanations, and actor search."
      },
      %{
        "name" => "Neighbourhood Graph",
        "description" =>
          "2-hop neighbourhood graph payloads (nodes, weighted multi-layer edges, clusters, and suggestions)."
      },
      %{
        "name" => "Opt-Out & Privacy",
        "description" =>
          "FEP-7e9f opt-out registration (HTTP Signature verified) and public opt-out status lookup."
      },
      %{
        "name" => "Crawl & Politeness",
        "description" =>
          "On-demand polite crawl queueing and transparent per-host daily crawl budget reporting."
      },
      %{
        "name" => "Federation & Peer Summary",
        "description" =>
          "FEP-7e9f ActivityPub inbox delivery and k-anonymised aggregate graph summaries for peer aggregators."
      },
      %{
        "name" => "Authentication & Accounts",
        "description" =>
          "Local account registration, password login, transparent Fediverse OAuth2 sign-in, profile updates, and live self-import."
      },
      %{
        "name" => "Personal History & Curation",
        "description" =>
          "Signed-in user history, bookmarks, and portable approved-suggestions lists (`amic-approved-suggestions/1`)."
      },
      %{
        "name" => "Per-User ActivityPub",
        "description" =>
          "Per-user ActivityPub `Person` endpoints, remote follow/unfollow, public note publishing, and user inbox delivery."
      },
      %{
        "name" => "Admin",
        "description" =>
          "Instance administration: user approvals/rejections/suspensions, invite codes, and batch seed crawling."
      }
    ]
  end
end
