defmodule AmicApi.OpenApi.Paths do
  @moduledoc """
  OpenAPI 3.0.3 path definitions for Amic's public, FEP-7e9f, graph, opt-out,
  crawl, and federation endpoints.
  """

  alias AmicApi.OpenApi.AccountPaths

  @doc """
  Return all OpenAPI path items merged into a single map.
  """
  @spec all() :: map()
  def all do
    health_and_discovery()
    |> Map.merge(suggestions_and_search())
    |> Map.merge(graph_and_optout())
    |> Map.merge(crawl_and_federation())
    |> Map.merge(AccountPaths.all())
  end

  # ---------------------------------------------------------------------------
  # Health & Discovery
  # ---------------------------------------------------------------------------

  defp health_and_discovery do
    %{
      "/health" => %{
        "get" => %{
          "tags" => ["Health & Discovery"],
          "operationId" => "getHealth",
          "summary" => "Liveness probe",
          "description" => "Returns `200 OK` whenever the HTTP server process is running.",
          "responses" => %{
            "200" => json_resp("Service is alive.", ref("HealthStatus"))
          }
        }
      },
      "/ready" => %{
        "get" => %{
          "tags" => ["Health & Discovery"],
          "operationId" => "getReady",
          "summary" => "Readiness probe (PostgreSQL check)",
          "description" =>
            "Runs a lightweight `SELECT 1` against PostgreSQL (2 s timeout). Returns `503` if the database is unreachable.",
          "responses" => %{
            "200" => json_resp("Service and database are ready.", ref("HealthStatus")),
            "503" => json_resp("Database unavailable.", ref("HealthStatus"))
          }
        }
      },
      "/openapi.json" => %{
        "get" => %{
          "tags" => ["Health & Discovery"],
          "operationId" => "getOpenApiSpec",
          "summary" => "OpenAPI 3.0.3 specification",
          "description" =>
            "Returns this machine-readable OpenAPI 3.0.3 document with `servers[0].url` set to this node's public origin. Requires an active login session and is rate-limited.",
          "security" => [%{"SessionCookie" => []}],
          "responses" => %{
            "200" => %{
              "description" => "OpenAPI 3.0.3 JSON specification.",
              "content" => %{"application/json" => %{"schema" => %{"type" => "object"}}}
            },
            "401" => ref_resp("Unauthorized"),
            "429" => ref_resp("TooManyRequests")
          }
        }
      },
      "/actor" => %{
        "get" => %{
          "tags" => ["Health & Discovery"],
          "operationId" => "getAggregatorActor",
          "summary" => "FEP-7e9f amic:Aggregator actor document",
          "description" =>
            "Returns this node's ActivityPub `Service` / `amic:Aggregator` actor document, " <>
              "including `inbox`, `amic:queryEndpoint`, `amic:supportedLanguages`, " <>
              "`amic:supportedSubjects`, `amic:vocabularyRevision`, and `publicKey`. " <>
              "FEP-844e capability discovery (`generator.implements`) is included only for " <>
              "authenticated sessions. Rate-limited.",
          "security" => [%{}, %{"SessionCookie" => []}],
          "responses" => %{
            "200" => json_resp("The aggregator actor document.", ref("AggregatorActor")),
            "429" => ref_resp("TooManyRequests")
          }
        }
      },
      "/.well-known/webfinger" => %{
        "get" => %{
          "tags" => ["Health & Discovery"],
          "operationId" => "getWebFinger",
          "summary" => "WebFinger JRD lookup",
          "description" =>
            "Resolves `acct:amic@<host>`, the aggregator actor URI, or any active local user " <>
              "(`acct:<username>@<host>`, `https://<host>/users/<username>`, `https://<host>/@<username>`).",
          "parameters" => [
            %{
              "name" => "resource",
              "in" => "query",
              "required" => true,
              "description" => "WebFinger resource URI (e.g. `acct:amic@amic.example`).",
              "schema" => %{"type" => "string"},
              "example" => "acct:amic@amic.example"
            }
          ],
          "responses" => %{
            "200" => %{
              "description" => "WebFinger JRD document.",
              "content" => %{
                "application/jrd+json" => %{"schema" => ref("WebFingerJrd")}
              }
            },
            "404" => ref_resp("NotFound")
          }
        }
      },
      "/.well-known/nodeinfo" => %{
        "get" => %{
          "tags" => ["Health & Discovery"],
          "operationId" => "getNodeInfoDiscovery",
          "summary" => "NodeInfo discovery links (FEP-f1d5)",
          "description" =>
            "Returns the NodeInfo JRD link pointing to this node's NodeInfo 2.1 document (`/nodeinfo/2.1`). Requires an active login session and is rate-limited.",
          "security" => [%{"SessionCookie" => []}],
          "responses" => %{
            "200" => %{
              "description" => "NodeInfo discovery links.",
              "content" => %{
                "application/json" => %{"schema" => ref("NodeInfoLinks")}
              }
            },
            "401" => ref_resp("Unauthorized"),
            "429" => ref_resp("TooManyRequests")
          }
        }
      },
      "/nodeinfo/2.1" => %{
        "get" => %{
          "tags" => ["Health & Discovery"],
          "operationId" => "getNodeInfo21",
          "summary" => "NodeInfo 2.1 server metadata",
          "description" =>
            "Returns NodeInfo 2.1 server metadata (`software`, `protocols`, `services`, `openRegistrations`, `usage`, and `metadata` with links to `/actor`, `/v1/suggestions`, `/openapi.json`, `/swagger`, and supported FEPs). Requires an active login session and is rate-limited.",
          "security" => [%{"SessionCookie" => []}],
          "responses" => %{
            "200" => %{
              "description" => "NodeInfo 2.1 document.",
              "content" => %{
                "application/json" => %{"schema" => ref("NodeInfo21")}
              }
            },
            "401" => ref_resp("Unauthorized"),
            "429" => ref_resp("TooManyRequests")
          }
        }
      },
      "/actor/outbox" =>
        ordered_collection_path("getAggregatorOutbox", "Aggregator outbox collection"),
      "/actor/followers" =>
        ordered_collection_path("getAggregatorFollowers", "Aggregator followers collection")
    }
  end

  defp ordered_collection_path(op_id, summary) do
    %{
      "get" => %{
        "tags" => ["Health & Discovery"],
        "operationId" => op_id,
        "summary" => summary,
        "description" => "ActivityStreams `OrderedCollection` for the aggregator actor.",
        "responses" => %{
          "200" => json_resp("ActivityStreams OrderedCollection.", ref("OrderedCollection"))
        }
      }
    }
  end

  # ---------------------------------------------------------------------------
  # Suggestions & Search
  # ---------------------------------------------------------------------------

  defp suggestions_and_search do
    %{
      "/v1/suggestions" => %{
        "post" => %{
          "tags" => ["Suggestions & Search"],
          "operationId" => "postSuggestions",
          "summary" => "Request FEP-7e9f subscription suggestions",
          "description" =>
            "The optional HTTP `amic:queryEndpoint` defined by FEP-7e9f. Returns ranked " <>
              "`amic:SuggestionCollection` results filtered by optional BCP 47 `languages` and " <>
              "`subjects` (AND across criteria, OR within a criterion), capped at 3 suggestions " <>
              "per instance.\n\n" <>
              "**Authorisation:** Unsigned requests are allowed when `personOfInterest` is " <>
              "`discoverable: true`. For `discoverable: false` actors, the caller must either " <>
              "sign the request with that actor's HTTP Signature or hold an active session " <>
              "owning that actor.\n\n" <>
              "**Auto-crawl:** If `personOfInterest` is not yet indexed and auto-crawl is enabled, " <>
              "returns `202 Accepted` with `status: \"crawl_queued\"`.",
          "security" => [%{}, %{"HttpSignature" => []}, %{"SessionCookie" => []}],
          "requestBody" => suggestion_request_body(),
          "responses" => %{
            "200" => %{
              "description" => "Ranked suggestion collection.",
              "headers" => %{
                "Cache-Control" => %{
                  "description" =>
                    "`public` or `private` with `max-age` matching graph cache TTL.",
                  "schema" => %{"type" => "string", "example" => "public, max-age=3600"}
                }
              },
              "content" => %{
                "application/activity+json" => %{"schema" => ref("SuggestionCollection")}
              }
            },
            "202" =>
              json_resp("Actor not yet indexed; polite crawl queued.", ref("CrawlQueuedResponse")),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "404" => ref_resp("NotFound"),
            "500" => ref_resp("InternalError")
          }
        }
      },
      "/v1/bridges" => %{
        "post" => %{
          "tags" => ["Suggestions & Search"],
          "operationId" => "postBridges",
          "summary" => "Echo-chamber-breaking bridge suggestions",
          "description" =>
            "Returns high-betweenness bridge accounts that connect the person of interest's " <>
              "neighbourhood to adjacent communities. Accepts the same `amic:SuggestionRequest` " <>
              "body as `/v1/suggestions`.",
          "requestBody" => suggestion_request_body(),
          "responses" => %{
            "200" => json_resp("Bridge suggestion collection.", ref("SuggestionCollection")),
            "400" => ref_resp("BadRequest"),
            "404" => ref_resp("NotFound")
          }
        }
      },
      "/v1/reciprocal" => %{
        "post" => %{
          "tags" => ["Suggestions & Search"],
          "operationId" => "postReciprocal",
          "summary" => "Reciprocal follower suggestions",
          "description" =>
            "Returns accounts that already follow `personOfInterest` which they do not follow " <>
              "back yet. Accepts an `amic:SuggestionRequest` body.",
          "requestBody" => suggestion_request_body(),
          "responses" => %{
            "200" => json_resp("Reciprocal suggestion collection.", ref("SuggestionCollection")),
            "400" => ref_resp("BadRequest"),
            "404" => ref_resp("NotFound")
          }
        }
      },
      "/v1/why-not/{ap_id}/{actor}" => %{
        "get" => %{
          "tags" => ["Suggestions & Search"],
          "operationId" => "getWhyNot",
          "summary" => "Explain why an actor was or was not suggested",
          "description" =>
            "Answers *\"Why isn't `actor` in `ap_id`'s suggestions?\"* by returning the first " <>
              "blocking rule (e.g. `already_followed`, `opted_out`, `not_discoverable`, " <>
              "`language_mismatch`, `not_reachable`, `below_cutoff`) or `suggested: true`.",
          "parameters" => [
            ref_param("ActorIdPath"),
            %{
              "name" => "actor",
              "in" => "path",
              "required" => true,
              "description" =>
                "Percent-encoded ActivityPub URI or handle of the candidate actor.",
              "schema" => %{"type" => "string"},
              "example" => "https%3A%2F%2Ffosstodon.example%2Fusers%2Fbob"
            },
            ref_param("LangsQuery")
          ],
          "responses" => %{
            "200" =>
              json_resp(
                "Explanation of why the candidate was or was not suggested.",
                ref("WhyNotResponse")
              ),
            "404" => ref_resp("NotFound")
          }
        }
      },
      "/v1/search" => %{
        "get" => %{
          "tags" => ["Suggestions & Search"],
          "operationId" => "searchActors",
          "summary" => "Search indexed discoverable actors",
          "description" =>
            "Case-insensitive exact/prefix search over indexed `discoverable: true`, non-opted-out " <>
              "actors by full `ap_id`, `@user@host`, username, or host.",
          "parameters" => [
            %{
              "name" => "q",
              "in" => "query",
              "required" => false,
              "description" => "Search term (handle, username, host, or actor URI).",
              "schema" => %{"type" => "string"},
              "example" => "alice"
            },
            ref_param("LimitQuery")
          ],
          "responses" => %{
            "200" => json_resp("Matching indexed actors.", ref("SearchResponse"))
          }
        }
      }
    }
  end

  defp suggestion_request_body do
    %{
      "required" => true,
      "content" => %{
        "application/activity+json" => %{
          "schema" => ref("SuggestionRequest"),
          "example" => %{
            "type" => "amic:SuggestionRequest",
            "personOfInterest" => "https://mastodon.example/users/alice",
            "languages" => ["ca", "en"],
            "subjects" => ["rust", "elixir"],
            "excludeBlocked" => true,
            "limit" => 10
          }
        },
        "application/json" => %{
          "schema" => ref("SuggestionRequest")
        }
      }
    }
  end

  # ---------------------------------------------------------------------------
  # Neighbourhood Graph & Opt-Out
  # ---------------------------------------------------------------------------

  defp graph_and_optout do
    %{
      "/v1/graph/{ap_id}" => %{
        "get" => %{
          "tags" => ["Neighbourhood Graph"],
          "operationId" => "getPublicGraph",
          "summary" => "Fetch an actor's 2-hop neighbourhood graph & suggestions",
          "description" =>
            "Returns a flat graph (`nodes`, `edges`, `suggestions`) around `ap_id` suitable for " <>
              "direct rendering by a client. Opted-out and non-discoverable neighbours are omitted.\n\n" <>
              "**Rate limit:** Uncached requests are limited to **1 per hour per actor** (`429` " <>
              "with `Retry-After`). Cached hits are served immediately.\n\n" <>
              "**Authorisation:** Unsigned for `discoverable: true` actors; requires HTTP Signature " <>
              "or owner session for `discoverable: false` actors.",
          "security" => [%{}, %{"HttpSignature" => []}, %{"SessionCookie" => []}],
          "parameters" => [
            ref_param("ActorIdPath"),
            ref_param("LimitQuery"),
            ref_param("LangsQuery")
          ],
          "responses" => %{
            "200" => %{
              "description" => "Neighbourhood graph payload.",
              "headers" => %{
                "Cache-Control" => %{
                  "description" => "Private cache TTL in seconds.",
                  "schema" => %{"type" => "string", "example" => "private, max-age=3600"}
                }
              },
              "content" => %{
                "application/activity+json" => %{"schema" => ref("PublicGraphResponse")}
              }
            },
            "202" =>
              json_resp("Actor not yet indexed; polite crawl queued.", ref("CrawlQueuedResponse")),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "404" => ref_resp("NotFound"),
            "429" => ref_resp("TooManyRequests"),
            "500" => ref_resp("InternalError")
          }
        }
      },
      "/v1/optout" => %{
        "post" => %{
          "tags" => ["Opt-Out & Privacy"],
          "operationId" => "postOptOut",
          "summary" => "Register a permanent opt-out",
          "description" =>
            "Excludes `actor` from all future suggestions (including suggestions generated for " <>
              "other people) and invalidates cached graph/suggestion responses mentioning them.\n\n" <>
              "**Anti-spoofing rule (FEP-7e9f):** Requires a valid HTTP Signature whose signing " <>
              "actor **matches** the `actor` field in the request body.",
          "security" => [%{"HttpSignature" => []}],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/activity+json" => %{
                "schema" => ref("OptOutRequest"),
                "example" => %{"actor" => "https://mastodon.example/users/dave"}
              },
              "application/json" => %{"schema" => ref("OptOutRequest")}
            }
          },
          "responses" => %{
            "202" => %{
              "description" => "Opt-out accepted.",
              "content" => %{
                "application/activity+json" => %{
                  "schema" => %{
                    "type" => "object",
                    "required" => ["status", "actor"],
                    "properties" => %{
                      "status" => %{"type" => "string", "enum" => ["accepted"]},
                      "actor" => %{"type" => "string", "format" => "uri"}
                    }
                  }
                }
              }
            },
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "500" => ref_resp("InternalError")
          }
        }
      },
      "/v1/optout/{ap_id}" => %{
        "get" => %{
          "tags" => ["Opt-Out & Privacy"],
          "operationId" => "getOptOutStatus",
          "summary" => "Check whether an actor has opted out",
          "description" => "Public read-only lookup of an actor's opt-out status.",
          "parameters" => [ref_param("ActorIdPath")],
          "responses" => %{
            "200" => json_resp("Opt-out status.", ref("OptOutStatusResponse"))
          }
        }
      }
    }
  end

  # ---------------------------------------------------------------------------
  # Crawl, Budgets & Federation
  # ---------------------------------------------------------------------------

  defp crawl_and_federation do
    %{
      "/v1/crawl" => %{
        "post" => %{
          "tags" => ["Crawl & Politeness"],
          "operationId" => "postCrawl",
          "summary" => "Queue an on-demand polite crawl",
          "description" =>
            "Queues a polite crawl for a public Fediverse actor URI or handle while enforcing " <>
              "SSRF protection, opt-outs, daily host budgets, and 5-minute Oban deduplication.",
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => ref("CrawlRequest"),
                "example" => %{"actor" => "@alice@mastodon.example"}
              }
            }
          },
          "responses" => %{
            "202" => json_resp("Crawl job queued.", ref("CrawlQueuedResponse")),
            "400" => ref_resp("BadRequest"),
            "422" => ref_resp("UnprocessableEntity")
          }
        }
      },
      "/v1/budgets" => %{
        "get" => %{
          "tags" => ["Crawl & Politeness"],
          "operationId" => "getBudgets",
          "summary" => "List daily crawl budgets across all hosts",
          "description" =>
            "Read-only, unauthenticated politeness audit endpoint showing how much of each " <>
              "instance's daily crawl allowance has been used today.",
          "responses" => %{
            "200" => json_resp("Daily per-host budget report.", ref("BudgetsReport"))
          }
        }
      },
      "/v1/budgets/{host}" => %{
        "get" => %{
          "tags" => ["Crawl & Politeness"],
          "operationId" => "getHostBudget",
          "summary" => "Get daily crawl budget for one host",
          "parameters" => [
            %{
              "name" => "host",
              "in" => "path",
              "required" => true,
              "description" => "Fediverse instance hostname (e.g. `mastodon.social`).",
              "schema" => %{"type" => "string"},
              "example" => "mastodon.social"
            }
          ],
          "responses" => %{
            "200" => json_resp("Host daily crawl budget status.", ref("BudgetRow"))
          }
        }
      },
      "/v1/summary" => %{
        "get" => %{
          "tags" => ["Federation & Peer Summary"],
          "operationId" => "getGraphSummary",
          "summary" => "K-anonymised aggregate corpus summary",
          "description" =>
            "Publishes aggregate topic, language, and host distributions for peer Amic " <>
              "aggregators. Never contains actor IDs or follow edges; hosts below the k-anonymity " <>
              "floor (default `k=5`) are bucketed under `\"other\"`.",
          "responses" => %{
            "200" => %{
              "description" => "Aggregate graph summary.",
              "headers" => %{
                "Cache-Control" => %{
                  "description" => "Public cache TTL in seconds.",
                  "schema" => %{"type" => "string", "example" => "public, max-age=3600"}
                }
              },
              "content" => %{
                "application/activity+json" => %{"schema" => ref("GraphSummary")}
              }
            }
          }
        }
      },
      "/actor/inbox" => inbox_path("postAggregatorInbox", "FEP-7e9f ActivityPub inbox (primary)"),
      "/inbox" => inbox_path("postSharedInbox", "FEP-7e9f ActivityPub inbox (shared alias)")
    }
  end

  defp inbox_path(op_id, summary) do
    %{
      "post" => %{
        "tags" => ["Federation & Peer Summary"],
        "operationId" => op_id,
        "summary" => summary,
        "description" =>
          "The **REQUIRED** FEP-7e9f delivery path. Requires a valid HTTP Signature.\n\n" <>
            "Accepted activities:\n" <>
            "- `Create` wrapping `amic:SuggestionRequest` — computes suggestions and delivers " <>
            "`Create(amic:SuggestionCollection)` to the sender's inbox.\n" <>
            "- `Create` wrapping `amic:OptOut` — records opt-out (signer must equal `object.actor`).\n" <>
            "- `Follow` — accepts and enqueues an `Accept` activity.\n" <>
            "- `Undo` wrapping `Follow` — acknowledges unfollow.",
        "security" => [%{"HttpSignature" => []}],
        "requestBody" => %{
          "required" => true,
          "content" => %{
            "application/activity+json" => %{
              "schema" => ref("InboxActivity"),
              "examples" => %{
                "suggestionRequest" => %{
                  "summary" => "Create(amic:SuggestionRequest)",
                  "value" => %{
                    "@context" => [
                      "https://www.w3.org/ns/activitystreams",
                      "https://w3id.org/fep/7e9f"
                    ],
                    "type" => "Create",
                    "actor" => "https://mastodon.example/users/alice",
                    "to" => "https://amic.example/actor",
                    "object" => %{
                      "type" => "amic:SuggestionRequest",
                      "personOfInterest" => "https://mastodon.example/users/alice",
                      "languages" => ["ca", "en"],
                      "subjects" => ["rust"],
                      "limit" => 10
                    }
                  }
                },
                "optOut" => %{
                  "summary" => "Create(amic:OptOut)",
                  "value" => %{
                    "@context" => [
                      "https://www.w3.org/ns/activitystreams",
                      "https://w3id.org/fep/7e9f"
                    ],
                    "type" => "Create",
                    "actor" => "https://mastodon.example/users/dave",
                    "to" => "https://amic.example/actor",
                    "object" => %{
                      "type" => "amic:OptOut",
                      "actor" => "https://mastodon.example/users/dave"
                    }
                  }
                }
              }
            }
          }
        },
        "responses" => %{
          "202" => %{
            "description" =>
              "Activity accepted (returns `SuggestionCollection` for suggestion requests, or status object).",
            "content" => %{"application/activity+json" => %{"schema" => %{"type" => "object"}}}
          },
          "400" => ref_resp("BadRequest"),
          "401" => ref_resp("Unauthorized"),
          "403" => ref_resp("Forbidden"),
          "404" => ref_resp("NotFound"),
          "422" => ref_resp("UnprocessableEntity"),
          "500" => ref_resp("InternalError")
        }
      }
    }
  end

  defp ref(name), do: %{"$ref" => "#/components/schemas/#{name}"}
  defp ref_param(name), do: %{"$ref" => "#/components/parameters/#{name}"}
  defp ref_resp(name), do: %{"$ref" => "#/components/responses/#{name}"}

  defp json_resp(description, schema) do
    %{
      "description" => description,
      "content" => %{
        "application/activity+json" => %{"schema" => schema}
      }
    }
  end
end
