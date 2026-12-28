defmodule AmicApi.OpenApi.Schemas do
  @moduledoc """
  Reusable OpenAPI 3.0.3 `components` (security schemes, parameters, responses,
  and JSON schemas) for `AmicApi.OpenApi`.
  """

  @doc """
  Return the full OpenAPI `components` object.
  """
  @spec components() :: map()
  def components do
    %{
      "securitySchemes" => security_schemes(),
      "parameters" => parameters(),
      "responses" => responses(),
      "schemas" =>
        core_schemas()
        |> Map.merge(graph_and_ops_schemas())
        |> Map.merge(activitypub_schemas())
        |> Map.merge(account_and_admin_schemas())
    }
  end

  defp security_schemes do
    %{
      "HttpSignature" => %{
        "type" => "apiKey",
        "in" => "header",
        "name" => "Signature",
        "description" =>
          "Draft-Cavage HTTP Signature (`rsa-sha256`). Must include `keyId`, `algorithm`, " <>
            "`headers`, and `signature`. `POST`/`PUT`/`PATCH` must sign `(request-target)`, " <>
            "`host`, `date`, and `digest` (`SHA-256=<base64>`). `GET` must sign " <>
            "`(request-target)`, `host`, and `date`."
      },
      "SessionCookie" => %{
        "type" => "apiKey",
        "in" => "cookie",
        "name" => "amic_session",
        "description" =>
          "HttpOnly session cookie set by `POST /v1/auth/login`, `POST /v1/auth/register` " <>
            "(with invite code), or `GET /v1/auth/fediverse/callback`."
      },
      "CsrfToken" => %{
        "type" => "apiKey",
        "in" => "header",
        "name" => "X-CSRF-Token",
        "description" =>
          "Per-session CSRF token returned by `POST /v1/auth/login`, `POST /v1/auth/register`, " <>
            "or `GET /v1/me`. Required alongside `SessionCookie` on all mutating `/v1/me/*`, " <>
            "`/v1/admin/*`, and `/v1/auth/logout` requests."
      }
    }
  end

  defp parameters do
    %{
      "ActorIdPath" => %{
        "name" => "ap_id",
        "in" => "path",
        "required" => true,
        "description" =>
          "Percent-encoded ActivityPub actor URI (e.g. `https%3A%2F%2Fmastodon.example%2Fusers%2Falice`) " <>
            "or Fediverse handle (`@alice@mastodon.example`).",
        "schema" => %{"type" => "string"},
        "example" => "https%3A%2F%2Fmastodon.example%2Fusers%2Falice"
      },
      "LangsQuery" => %{
        "name" => "langs",
        "in" => "query",
        "required" => false,
        "description" =>
          "Comma-separated BCP 47 language tags to filter suggestions (e.g. `en,ca`).",
        "schema" => %{"type" => "string"},
        "example" => "en,ca"
      },
      "LimitQuery" => %{
        "name" => "limit",
        "in" => "query",
        "required" => false,
        "description" => "Maximum number of items to return (default 20, max 100).",
        "schema" => %{"type" => "integer", "minimum" => 1, "maximum" => 100, "default" => 20}
      },
      "UsernamePath" => %{
        "name" => "username",
        "in" => "path",
        "required" => true,
        "description" => "Local Amic username (lowercase letters, digits, underscores).",
        "schema" => %{"type" => "string", "minLength" => 3, "maxLength" => 30},
        "example" => "alice"
      }
    }
  end

  defp responses do
    %{
      "BadRequest" => error_response("Malformed JSON or invalid request payload."),
      "Unauthorized" => error_response("Missing or invalid HTTP Signature, or sign-in required."),
      "Forbidden" =>
        error_response(
          "Authenticated caller is not authorised for this resource or invalid CSRF token."
        ),
      "NotFound" => error_response("Requested actor, user, or resource was not found."),
      "UnprocessableEntity" =>
        error_response("Validation failed or unsupported ActivityPub type."),
      "TooManyRequests" => %{
        "description" => "Rate limit exceeded (1 uncached graph request per hour per actor).",
        "headers" => %{
          "Retry-After" => %{
            "description" => "Seconds until the caller may retry.",
            "schema" => %{"type" => "integer", "example" => 2820}
          }
        },
        "content" => %{
          "application/activity+json" => %{
            "schema" => %{"$ref" => "#/components/schemas/ErrorResponse"},
            "example" => %{
              "error" => "rate_limited",
              "message" => "This graph was requested recently. Try again in 47 minutes."
            }
          }
        }
      },
      "InternalError" => error_response("Unexpected server error.")
    }
  end

  defp error_response(description) do
    %{
      "description" => description,
      "content" => %{
        "application/activity+json" => %{
          "schema" => %{"$ref" => "#/components/schemas/ErrorResponse"}
        }
      }
    }
  end

  defp core_schemas do
    %{
      "ErrorResponse" => %{
        "type" => "object",
        "required" => ["error", "message"],
        "properties" => %{
          "error" => %{
            "type" => "string",
            "description" => "Stable machine-readable error code.",
            "example" => "not_found"
          },
          "message" => %{
            "type" => "string",
            "description" => "Human-readable explanation of the failure.",
            "example" => "That actor is not in the index."
          }
        }
      },
      "HealthStatus" => %{
        "type" => "object",
        "required" => ["status", "service"],
        "properties" => %{
          "status" => %{"type" => "string", "enum" => ["ok", "unavailable"], "example" => "ok"},
          "service" => %{"type" => "string", "example" => "amic"}
        }
      },
      "SuggestionRequest" => %{
        "type" => "object",
        "description" =>
          "FEP-7e9f `amic:SuggestionRequest`. Criteria combine as AND across criteria and OR within a criterion.",
        "required" => ["type", "personOfInterest"],
        "properties" => %{
          "@context" => %{
            "description" => "Optional JSON-LD context.",
            "oneOf" => [
              %{"type" => "string"},
              %{"type" => "array", "items" => %{"type" => "string"}}
            ]
          },
          "type" => %{
            "type" => "string",
            "enum" => [
              "amic:SuggestionRequest",
              "SuggestionRequest",
              "https://w3id.org/fep/7e9f#SuggestionRequest"
            ],
            "example" => "amic:SuggestionRequest"
          },
          "personOfInterest" => %{
            "type" => "string",
            "description" => "Actor URI or Fediverse handle to generate suggestions for.",
            "example" => "https://mastodon.example/users/alice"
          },
          "languages" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "description" =>
              "Optional BCP 47 language tags (e.g. `[\"en\", \"ca\"]`). Invalid tags are ignored.",
            "example" => ["ca", "en"]
          },
          "subjects" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "description" =>
              "Optional lowercase subject terms. Unknown subjects are ignored rather than failing.",
            "example" => ["rust", "elixir"]
          },
          "excludeBlocked" => %{
            "type" => "boolean",
            "default" => true,
            "description" =>
              "Exclude actors blocked or muted by the person of interest when known."
          },
          "limit" => %{
            "type" => "integer",
            "minimum" => 1,
            "maximum" => 100,
            "default" => 10,
            "description" => "Maximum number of suggestions to return (clamped to 100)."
          }
        }
      },
      "SuggestionItem" => %{
        "type" => "object",
        "required" => ["type", "suggestion", "confidence", "reason"],
        "properties" => %{
          "type" => %{"type" => "string", "enum" => ["amic:Suggestion"]},
          "suggestion" => %{
            "type" => "string",
            "format" => "uri",
            "description" => "ActivityPub `@id` of the suggested actor.",
            "example" => "https://fosstodon.example/users/bob"
          },
          "confidence" => %{
            "type" => "number",
            "format" => "float",
            "minimum" => 0.0,
            "maximum" => 1.0,
            "description" => "Relative confidence score (not a probability).",
            "example" => 0.82
          },
          "reason" => %{
            "type" => "array",
            "minItems" => 1,
            "items" => %{"type" => "string"},
            "description" => "Human-readable explanation strings derived from public data.",
            "example" => ["shares 14 subscriptions with you", "posts about rust, elixir"]
          }
        }
      },
      "SuggestionCollection" => %{
        "type" => "object",
        "description" =>
          "FEP-7e9f `amic:SuggestionCollection`, sorted by descending `confidence` and capped at 3 suggestions per instance.",
        "required" => ["type", "personOfInterest", "totalItems", "orderedItems"],
        "properties" => %{
          "id" => %{"type" => "string", "format" => "uri"},
          "type" => %{"type" => "string", "enum" => ["amic:SuggestionCollection"]},
          "attributedTo" => %{
            "type" => "string",
            "format" => "uri",
            "example" => "https://amic.example/actor"
          },
          "personOfInterest" => %{
            "type" => "string",
            "format" => "uri",
            "example" => "https://mastodon.example/users/alice"
          },
          "totalItems" => %{"type" => "integer", "minimum" => 0, "example" => 2},
          "orderedItems" => %{
            "type" => "array",
            "items" => %{"$ref" => "#/components/schemas/SuggestionItem"}
          }
        }
      },
      "CrawlQueuedResponse" => %{
        "type" => "object",
        "required" => ["status", "actor", "message"],
        "properties" => %{
          "status" => %{"type" => "string", "enum" => ["crawl_queued"]},
          "actor" => %{"type" => "string", "format" => "uri"},
          "message" => %{"type" => "string"}
        }
      },
      "SearchActor" => %{
        "type" => "object",
        "required" => ["id", "username", "host", "label"],
        "properties" => %{
          "id" => %{"type" => "string", "format" => "uri"},
          "username" => %{"type" => "string", "nullable" => true},
          "host" => %{"type" => "string", "nullable" => true},
          "label" => %{"type" => "string", "example" => "@alice@mastodon.example"}
        }
      },
      "SearchResponse" => %{
        "type" => "object",
        "required" => ["query", "actors"],
        "properties" => %{
          "query" => %{"type" => "string", "example" => "alice"},
          "actors" => %{
            "type" => "array",
            "items" => %{"$ref" => "#/components/schemas/SearchActor"}
          }
        }
      },
      "WhyNotResponse" => %{
        "type" => "object",
        "required" => ["personOfInterest", "actor", "suggested", "reason", "message"],
        "properties" => %{
          "personOfInterest" => %{"type" => "string", "format" => "uri"},
          "actor" => %{"type" => "string", "format" => "uri"},
          "suggested" => %{"type" => "boolean"},
          "reason" => %{
            "type" => "string",
            "nullable" => true,
            "enum" => [
              nil,
              "self",
              "opted_out",
              "not_discoverable",
              "inactive",
              "unknown_actor",
              "already_followed",
              "language_mismatch",
              "subject_mismatch",
              "excluded",
              "not_reachable",
              "below_cutoff"
            ],
            "description" => "First blocking reason, or `null` when the actor would be suggested."
          },
          "message" => %{"type" => "string"}
        }
      }
    }
  end

  defp graph_and_ops_schemas do
    %{
      "GraphNode" => %{
        "type" => "object",
        "required" => [
          "id",
          "name",
          "host",
          "langs",
          "topics",
          "inclination",
          "seed",
          "followed",
          "quality",
          "cluster"
        ],
        "properties" => %{
          "id" => %{"type" => "string", "format" => "uri"},
          "name" => %{"type" => "string"},
          "host" => %{"type" => "string", "nullable" => true},
          "langs" => %{"type" => "array", "items" => %{"type" => "string"}},
          "topics" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "maxItems" => 8
          },
          "inclination" => %{
            "type" => "string",
            "description" => "One-line human-readable content summary or topic inclination."
          },
          "seed" => %{"type" => "boolean"},
          "followed" => %{"type" => "boolean"},
          "quality" => %{
            "type" => "number",
            "format" => "float",
            "minimum" => 0.0,
            "maximum" => 1.0
          },
          "cluster" => %{"type" => "string", "enum" => ["seed", "top_10", "next_20", "others"]}
        }
      },
      "GraphEdge" => %{
        "type" => "object",
        "required" => ["from", "to", "weight", "layers"],
        "properties" => %{
          "from" => %{"type" => "string", "format" => "uri"},
          "to" => %{"type" => "string", "format" => "uri"},
          "weight" => %{"type" => "number", "format" => "float"},
          "layers" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "example" => ["social"]
          }
        }
      },
      "GraphSuggestion" => %{
        "type" => "object",
        "required" => ["actor", "confidence", "reasons", "summary"],
        "properties" => %{
          "actor" => %{"type" => "string", "format" => "uri"},
          "confidence" => %{"type" => "number", "format" => "float"},
          "reasons" => %{"type" => "array", "items" => %{"type" => "string"}},
          "summary" => %{"type" => "string", "nullable" => true}
        }
      },
      "PublicGraphResponse" => %{
        "type" => "object",
        "required" => ["personOfInterest", "generatedAt", "nodes", "edges", "suggestions"],
        "properties" => %{
          "personOfInterest" => %{"type" => "string", "format" => "uri"},
          "generatedAt" => %{"type" => "string", "format" => "date-time"},
          "note" => %{
            "type" => "string",
            "description" => "Optional notice when fallback depth/language relaxation was used."
          },
          "nodes" => %{
            "type" => "array",
            "items" => %{"$ref" => "#/components/schemas/GraphNode"}
          },
          "edges" => %{
            "type" => "array",
            "items" => %{"$ref" => "#/components/schemas/GraphEdge"}
          },
          "suggestions" => %{
            "type" => "array",
            "items" => %{"$ref" => "#/components/schemas/GraphSuggestion"}
          }
        }
      },
      "OptOutRequest" => %{
        "type" => "object",
        "required" => ["actor"],
        "properties" => %{
          "actor" => %{
            "type" => "string",
            "format" => "uri",
            "description" => "Must match the actor that signed the HTTP Signature.",
            "example" => "https://mastodon.example/users/dave"
          }
        }
      },
      "OptOutStatusResponse" => %{
        "type" => "object",
        "required" => ["actor", "optedOut"],
        "properties" => %{
          "actor" => %{"type" => "string", "format" => "uri"},
          "optedOut" => %{"type" => "boolean"}
        }
      },
      "BudgetRow" => %{
        "type" => "object",
        "required" => ["host", "used", "limit", "remaining", "exhausted"],
        "properties" => %{
          "host" => %{"type" => "string", "example" => "mastodon.example"},
          "used" => %{"type" => "integer", "minimum" => 0, "example" => 42},
          "limit" => %{"type" => "integer", "minimum" => 1, "example" => 500},
          "remaining" => %{"type" => "integer", "minimum" => 0, "example" => 458},
          "exhausted" => %{"type" => "boolean", "example" => false}
        }
      },
      "BudgetsReport" => %{
        "type" => "object",
        "required" => ["day", "hosts"],
        "properties" => %{
          "day" => %{"type" => "string", "format" => "date", "example" => "2026-12-28"},
          "hosts" => %{
            "type" => "array",
            "items" => %{"$ref" => "#/components/schemas/BudgetRow"}
          }
        }
      },
      "GraphSummary" => %{
        "type" => "object",
        "description" =>
          "K-anonymised aggregate corpus summary for peer aggregators. Never contains actor IDs or edges.",
        "required" => ["type", "generatedAt", "actors", "follows", "topics", "languages", "hosts"],
        "properties" => %{
          "type" => %{"type" => "string", "enum" => ["amic:GraphSummary"]},
          "attributedTo" => %{"type" => "string", "format" => "uri"},
          "generatedAt" => %{"type" => "string", "format" => "date-time"},
          "actors" => %{"type" => "integer", "minimum" => 0},
          "follows" => %{"type" => "integer", "minimum" => 0},
          "topics" => %{
            "type" => "object",
            "additionalProperties" => %{"type" => "integer"}
          },
          "languages" => %{
            "type" => "object",
            "additionalProperties" => %{"type" => "integer"}
          },
          "hosts" => %{
            "type" => "object",
            "description" =>
              "Hosts below the k-anonymity floor (default k=5) are bucketed under `\"other\"`.",
            "additionalProperties" => %{"type" => "integer"}
          }
        }
      },
      "CrawlRequest" => %{
        "type" => "object",
        "description" => "Provide either `actor` or `url`.",
        "properties" => %{
          "actor" => %{
            "type" => "string",
            "description" => "Actor URI or Fediverse handle.",
            "example" => "@alice@mastodon.example"
          },
          "url" => %{
            "type" => "string",
            "format" => "uri",
            "description" => "Alternative field for the actor URI."
          }
        }
      }
    }
  end

  defp activitypub_schemas do
    %{
      "PublicKey" => %{
        "type" => "object",
        "required" => ["id", "owner", "publicKeyPem"],
        "properties" => %{
          "id" => %{"type" => "string", "format" => "uri"},
          "owner" => %{"type" => "string", "format" => "uri"},
          "publicKeyPem" => %{"type" => "string"}
        }
      },
      "Fep844eGenerator" => %{
        "type" => "object",
        "description" =>
          "FEP-844e `Application` generator object advertising supported FEPs and protocol specifications.",
        "required" => ["type", "name", "implements"],
        "properties" => %{
          "type" => %{"type" => "string", "enum" => ["Application"]},
          "name" => %{"type" => "string", "example" => "Amic"},
          "url" => %{"type" => "string", "format" => "uri"},
          "implements" => %{
            "type" => "array",
            "items" => %{
              "type" => "object",
              "required" => ["href", "name"],
              "properties" => %{
                "href" => %{"type" => "string", "format" => "uri"},
                "name" => %{"type" => "string"}
              }
            }
          }
        }
      },
      "NodeInfoLinks" => %{
        "type" => "object",
        "description" => "NodeInfo JRD discovery document served at `/.well-known/nodeinfo`.",
        "required" => ["links"],
        "properties" => %{
          "links" => %{
            "type" => "array",
            "items" => %{
              "type" => "object",
              "required" => ["rel", "href"],
              "properties" => %{
                "rel" => %{
                  "type" => "string",
                  "example" => "http://nodeinfo.diaspora.software/ns/schema/2.1"
                },
                "href" => %{
                  "type" => "string",
                  "format" => "uri",
                  "example" => "https://amic.example/nodeinfo/2.1"
                }
              }
            }
          }
        }
      },
      "NodeInfo21" => %{
        "type" => "object",
        "description" => "NodeInfo 2.1 server metadata document (FEP-f1d5).",
        "required" => [
          "version",
          "software",
          "protocols",
          "services",
          "openRegistrations",
          "usage",
          "metadata"
        ],
        "properties" => %{
          "version" => %{"type" => "string", "enum" => ["2.1"]},
          "software" => %{
            "type" => "object",
            "required" => ["name", "version"],
            "properties" => %{
              "name" => %{"type" => "string", "example" => "amic"},
              "version" => %{"type" => "string", "example" => "0.1.0"},
              "repository" => %{"type" => "string", "format" => "uri"},
              "homepage" => %{"type" => "string", "format" => "uri"}
            }
          },
          "protocols" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "example" => ["activitypub"]
          },
          "services" => %{
            "type" => "object",
            "required" => ["inbound", "outbound"],
            "properties" => %{
              "inbound" => %{"type" => "array", "items" => %{"type" => "string"}},
              "outbound" => %{"type" => "array", "items" => %{"type" => "string"}}
            }
          },
          "openRegistrations" => %{"type" => "boolean", "example" => false},
          "usage" => %{
            "type" => "object",
            "properties" => %{
              "users" => %{
                "type" => "object",
                "properties" => %{
                  "total" => %{"type" => "integer", "minimum" => 0},
                  "activeHalfyear" => %{"type" => "integer", "minimum" => 0},
                  "activeMonth" => %{"type" => "integer", "minimum" => 0}
                }
              },
              "localPosts" => %{"type" => "integer", "minimum" => 0}
            }
          },
          "metadata" => %{
            "type" => "object",
            "properties" => %{
              "nodeName" => %{"type" => "string"},
              "nodeDescription" => %{"type" => "string"},
              "aggregator" => %{"type" => "string", "format" => "uri"},
              "queryEndpoint" => %{"type" => "string", "format" => "uri"},
              "openapi" => %{"type" => "string", "format" => "uri"},
              "swagger" => %{"type" => "string", "format" => "uri"},
              "fep" => %{"type" => "array", "items" => %{"type" => "string", "format" => "uri"}},
              "vocabularyRevision" => %{"type" => "integer"}
            }
          }
        }
      },
      "AggregatorActor" => %{
        "type" => "object",
        "description" =>
          "FEP-7e9f `amic:Aggregator` ActivityPub `Service` actor document with FEP-844e `generator.implements`.",
        "required" => [
          "@context",
          "id",
          "type",
          "preferredUsername",
          "name",
          "inbox",
          "outbox",
          "followers"
        ],
        "properties" => %{
          "@context" => %{"type" => "array", "items" => %{}},
          "id" => %{"type" => "string", "format" => "uri"},
          "type" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "example" => ["Service", "amic:Aggregator"]
          },
          "preferredUsername" => %{"type" => "string", "example" => "amic"},
          "name" => %{"type" => "string", "example" => "Amic"},
          "summary" => %{"type" => "string"},
          "inbox" => %{"type" => "string", "format" => "uri"},
          "outbox" => %{"type" => "string", "format" => "uri"},
          "followers" => %{"type" => "string", "format" => "uri"},
          "generator" => %{"$ref" => "#/components/schemas/Fep844eGenerator"},
          "amic:queryEndpoint" => %{"type" => "string", "format" => "uri"},
          "amic:supportedLanguages" => %{"type" => "array", "items" => %{"type" => "string"}},
          "amic:supportedSubjects" => %{"type" => "array", "items" => %{"type" => "string"}},
          "amic:vocabularyRevision" => %{"type" => "integer", "example" => 1},
          "publicKey" => %{"$ref" => "#/components/schemas/PublicKey"}
        }
      },
      "WebFingerJrd" => %{
        "type" => "object",
        "required" => ["subject", "links"],
        "properties" => %{
          "subject" => %{"type" => "string", "example" => "acct:amic@amic.example"},
          "aliases" => %{"type" => "array", "items" => %{"type" => "string"}},
          "links" => %{
            "type" => "array",
            "items" => %{
              "type" => "object",
              "properties" => %{
                "rel" => %{"type" => "string"},
                "type" => %{"type" => "string"},
                "href" => %{"type" => "string", "format" => "uri"}
              }
            }
          }
        }
      },
      "OrderedCollection" => %{
        "type" => "object",
        "required" => ["@context", "id", "type", "totalItems", "orderedItems"],
        "properties" => %{
          "@context" => %{"type" => "string"},
          "id" => %{"type" => "string", "format" => "uri"},
          "type" => %{"type" => "string", "enum" => ["OrderedCollection"]},
          "totalItems" => %{"type" => "integer", "minimum" => 0},
          "orderedItems" => %{"type" => "array", "items" => %{}}
        }
      },
      "PersonActor" => %{
        "type" => "object",
        "description" =>
          "ActivityPub `Person` actor document for a locally registered Amic user.",
        "properties" => %{
          "@context" => %{"type" => "array", "items" => %{}},
          "id" => %{"type" => "string", "format" => "uri"},
          "type" => %{"type" => "string", "enum" => ["Person"]},
          "preferredUsername" => %{"type" => "string"},
          "name" => %{"type" => "string"},
          "summary" => %{"type" => "string"},
          "url" => %{"type" => "string", "format" => "uri"},
          "inbox" => %{"type" => "string", "format" => "uri"},
          "outbox" => %{"type" => "string", "format" => "uri"},
          "followers" => %{"type" => "string", "format" => "uri"},
          "following" => %{"type" => "string", "format" => "uri"},
          "endpoints" => %{
            "type" => "object",
            "properties" => %{"sharedInbox" => %{"type" => "string", "format" => "uri"}}
          },
          "generator" => %{"$ref" => "#/components/schemas/Fep844eGenerator"},
          "discoverable" => %{"type" => "boolean"},
          "manuallyApprovesFollowers" => %{"type" => "boolean"},
          "publicKey" => %{"$ref" => "#/components/schemas/PublicKey"}
        }
      },
      "ActivityPubNote" => %{
        "type" => "object",
        "properties" => %{
          "@context" => %{"type" => "string"},
          "id" => %{"type" => "string", "format" => "uri"},
          "type" => %{"type" => "string", "enum" => ["Note"]},
          "attributedTo" => %{"type" => "string", "format" => "uri"},
          "published" => %{"type" => "string", "format" => "date-time"},
          "to" => %{"type" => "array", "items" => %{"type" => "string"}},
          "cc" => %{"type" => "array", "items" => %{"type" => "string"}},
          "content" => %{"type" => "string"},
          "inReplyTo" => %{"type" => "string", "format" => "uri"}
        }
      },
      "InboxActivity" => %{
        "type" => "object",
        "required" => ["type"],
        "description" =>
          "Signed ActivityPub activity: `Create` (wrapping `amic:SuggestionRequest` or `amic:OptOut`), `Follow`, or `Undo` (wrapping `Follow`).",
        "properties" => %{
          "@context" => %{
            "oneOf" => [
              %{"type" => "string"},
              %{"type" => "array", "items" => %{"type" => "string"}}
            ]
          },
          "id" => %{"type" => "string", "format" => "uri"},
          "type" => %{"type" => "string", "example" => "Create"},
          "actor" => %{"type" => "string", "format" => "uri"},
          "to" => %{
            "oneOf" => [
              %{"type" => "string"},
              %{"type" => "array", "items" => %{"type" => "string"}}
            ]
          },
          "object" => %{"type" => "object"}
        }
      }
    }
  end

  defp account_and_admin_schemas do
    %{
      "LocalUser" => %{
        "type" => "object",
        "properties" => %{
          "id" => %{"type" => "integer"},
          "username" => %{"type" => "string"},
          "display_name" => %{"type" => "string"},
          "bio" => %{"type" => "string"},
          "role" => %{"type" => "string", "enum" => ["user", "admin"]},
          "status" => %{
            "type" => "string",
            "enum" => ["pending", "active", "rejected", "suspended"]
          },
          "discoverable" => %{"type" => "boolean"},
          "auth_provider" => %{"type" => "string", "enum" => ["local", "fediverse"]},
          "external_ap_id" => %{"type" => "string", "nullable" => true},
          "external_host" => %{"type" => "string", "nullable" => true},
          "external_handle" => %{"type" => "string", "nullable" => true},
          "self_import_enabled" => %{"type" => "boolean"},
          "last_self_import_at" => %{
            "type" => "string",
            "format" => "date-time",
            "nullable" => true
          },
          "last_self_import_error" => %{"type" => "string", "nullable" => true},
          "handle" => %{"type" => "string"},
          "local_handle" => %{"type" => "string"},
          "actor_id" => %{"type" => "string", "format" => "uri"},
          "profile_url" => %{"type" => "string", "format" => "uri"}
        }
      },
      "AdminUser" => %{
        "allOf" => [
          %{"$ref" => "#/components/schemas/LocalUser"},
          %{
            "type" => "object",
            "properties" => %{
              "registration_note" => %{"type" => "string", "nullable" => true},
              "invite_code_id" => %{"type" => "integer", "nullable" => true},
              "approved_at" => %{"type" => "string", "format" => "date-time", "nullable" => true},
              "inserted_at" => %{"type" => "string", "format" => "date-time", "nullable" => true}
            }
          }
        ]
      },
      "HistoryItem" => %{
        "type" => "object",
        "properties" => %{
          "id" => %{"type" => "integer"},
          "kind" => %{
            "type" => "string",
            "enum" => ["search", "graph", "bookmark", "dismiss", "approve"]
          },
          "query" => %{"type" => "string"},
          "label" => %{"type" => "string"},
          "metadata" => %{"type" => "object"},
          "inserted_at" => %{"type" => "string", "format" => "date-time", "nullable" => true}
        }
      },
      "ApprovedSuggestionsDocument" => %{
        "type" => "object",
        "description" => "Portable approved-suggestions export (`amic-approved-suggestions/1`).",
        "required" => ["format", "exportedAt", "actor", "handle", "items"],
        "properties" => %{
          "format" => %{"type" => "string", "enum" => ["amic-approved-suggestions/1"]},
          "exportedAt" => %{"type" => "string", "format" => "date-time"},
          "actor" => %{"type" => "string", "format" => "uri"},
          "handle" => %{"type" => "string"},
          "items" => %{
            "type" => "array",
            "items" => %{
              "type" => "object",
              "required" => ["actor"],
              "properties" => %{
                "actor" => %{"type" => "string", "format" => "uri"},
                "handle" => %{"type" => "string"},
                "note" => %{"type" => "string", "nullable" => true, "maxLength" => 2000},
                "approvedAt" => %{"type" => "string", "format" => "date-time", "nullable" => true}
              }
            }
          }
        }
      },
      "InviteCode" => %{
        "type" => "object",
        "properties" => %{
          "id" => %{"type" => "integer"},
          "code" => %{"type" => "string"},
          "max_uses" => %{"type" => "integer", "minimum" => 1, "maximum" => 1000},
          "uses_count" => %{"type" => "integer", "minimum" => 0},
          "note" => %{"type" => "string", "nullable" => true},
          "active" => %{"type" => "boolean"},
          "revoked_at" => %{"type" => "string", "format" => "date-time", "nullable" => true},
          "inserted_at" => %{"type" => "string", "format" => "date-time", "nullable" => true}
        }
      },
      "LocalNoteSummary" => %{
        "type" => "object",
        "properties" => %{
          "id" => %{"type" => "integer"},
          "ap_id" => %{"type" => "string", "format" => "uri"},
          "content" => %{"type" => "string"},
          "published_at" => %{"type" => "string", "format" => "date-time"}
        }
      }
    }
  end
end
