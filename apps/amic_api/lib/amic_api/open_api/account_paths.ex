defmodule AmicApi.OpenApi.AccountPaths do
  @moduledoc """
  OpenAPI 3.0.3 path definitions for authentication, accounts, personal history
  & curation, per-user ActivityPub endpoints, and instance administration.
  """

  @doc """
  Return all account, curation, per-user ActivityPub, and admin path items.
  """
  @spec all() :: map()
  def all do
    auth_and_profile()
    |> Map.merge(history_and_curation())
    |> Map.merge(per_user_activitypub())
    |> Map.merge(admin_paths())
  end

  # ---------------------------------------------------------------------------
  # Authentication & Accounts
  # ---------------------------------------------------------------------------

  defp auth_and_profile do
    %{
      "/v1/auth/register" => %{
        "post" => %{
          "tags" => ["Authentication & Accounts"],
          "operationId" => "registerUser",
          "summary" => "Register a local Amic account",
          "description" =>
            "Creates a local user (with an RSA-2048 ActivityPub keypair). With a valid " <>
              "`invite_code`, the account is immediately `active` (`201 Created`) and a session " <>
              "cookie + `csrf_token` are issued. Without an invite code, the account is created as " <>
              "`pending` (`202 Accepted`) for admin approval.",
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "required" => ["username", "password"],
                  "properties" => %{
                    "username" => %{"type" => "string", "minLength" => 3, "maxLength" => 30},
                    "password" => %{"type" => "string", "minLength" => 10},
                    "display_name" => %{"type" => "string", "maxLength" => 80},
                    "bio" => %{"type" => "string", "maxLength" => 500},
                    "invite_code" => %{"type" => "string"},
                    "registration_note" => %{"type" => "string"},
                    "discoverable" => %{"type" => "boolean", "default" => true}
                  }
                }
              }
            }
          },
          "responses" => %{
            "201" =>
              json_resp("Account activated via invite code (session cookie set).", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["active"]},
                  "message" => %{"type" => "string"},
                  "user" => ref("LocalUser"),
                  "csrf_token" => %{"type" => "string"}
                }
              }),
            "202" =>
              json_resp("Registration pending admin approval.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["pending"]},
                  "message" => %{"type" => "string"},
                  "user" => ref("LocalUser")
                }
              }),
            "400" => ref_resp("BadRequest"),
            "422" => ref_resp("UnprocessableEntity")
          }
        }
      },
      "/v1/auth/login" => %{
        "post" => %{
          "tags" => ["Authentication & Accounts"],
          "operationId" => "loginUser",
          "summary" => "Sign in with username and password",
          "description" => "Sets the `amic_session` HttpOnly cookie and returns `csrf_token`.",
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "required" => ["username", "password"],
                  "properties" => %{
                    "username" => %{"type" => "string"},
                    "password" => %{"type" => "string"}
                  }
                }
              }
            }
          },
          "responses" => %{
            "200" =>
              json_resp("Authenticated.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["ok"]},
                  "user" => ref("LocalUser"),
                  "csrf_token" => %{"type" => "string"}
                }
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden")
          }
        }
      },
      "/v1/auth/logout" => %{
        "post" => %{
          "tags" => ["Authentication & Accounts"],
          "operationId" => "logoutUser",
          "summary" => "Sign out and clear session cookie",
          "security" => [%{"SessionCookie" => [], "CsrfToken" => []}],
          "responses" => %{
            "200" => json_resp("Signed out.", status_ok_schema()),
            "403" => ref_resp("Forbidden")
          }
        }
      },
      "/v1/auth/fediverse/start" => %{
        "post" => %{
          "tags" => ["Authentication & Accounts"],
          "operationId" => "startFediverseOAuth",
          "summary" => "Start Mastodon-compatible Fediverse OAuth2 sign-in",
          "description" =>
            "Dynamically registers an OAuth client on the user's Fediverse instance (if not cached) " <>
              "and returns an `authorize_url` to redirect the user's browser to.",
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "properties" => %{
                    "instance" => %{"type" => "string", "example" => "mastodon.social"},
                    "handle" => %{"type" => "string", "example" => "@alice@mastodon.social"},
                    "return_to" => %{"type" => "string", "default" => "/account"}
                  }
                }
              }
            }
          },
          "responses" => %{
            "200" =>
              json_resp("OAuth authorization URL.", %{
                "type" => "object",
                "required" => ["authorize_url"],
                "properties" => %{"authorize_url" => %{"type" => "string", "format" => "uri"}}
              }),
            "400" => ref_resp("BadRequest"),
            "502" =>
              json_resp(
                "Upstream Fediverse instance OAuth registration failed.",
                ref("ErrorResponse")
              )
          }
        }
      },
      "/v1/auth/fediverse/callback" => %{
        "get" => %{
          "tags" => ["Authentication & Accounts"],
          "operationId" => "fediverseOAuthCallback",
          "summary" => "Complete Fediverse OAuth2 callback",
          "description" =>
            "Exchanges the OAuth2 `code` + `state`, provisions or updates the user's account, " <>
              "sets `amic_session`, and responds with `302 Found` to `return_to` (or `/login?error=...`).",
          "parameters" => [
            %{"name" => "code", "in" => "query", "schema" => %{"type" => "string"}},
            %{"name" => "state", "in" => "query", "schema" => %{"type" => "string"}},
            %{"name" => "error", "in" => "query", "schema" => %{"type" => "string"}}
          ],
          "responses" => %{
            "302" => %{
              "description" =>
                "Redirect to `return_to` on success or `/login?error=...` on failure.",
              "headers" => %{"Location" => %{"schema" => %{"type" => "string"}}}
            }
          }
        }
      },
      "/v1/me" => %{
        "get" => %{
          "tags" => ["Authentication & Accounts"],
          "operationId" => "getMe",
          "summary" => "Get current session, profile, follows, and notes",
          "description" =>
            "Returns `authenticated: false` when no valid session cookie is present, or full " <>
              "profile, `csrf_token`, `followers`, `following`, and recent `notes` when signed in.",
          "security" => [%{}, %{"SessionCookie" => []}],
          "responses" => %{
            "200" =>
              json_resp("Current authentication state and user details.", %{
                "type" => "object",
                "required" => ["authenticated", "user"],
                "properties" => %{
                  "authenticated" => %{"type" => "boolean"},
                  "csrf_token" => %{"type" => "string"},
                  "user" => %{"allOf" => [ref("LocalUser")], "nullable" => true},
                  "followers" => %{"type" => "array", "items" => %{"type" => "string"}},
                  "following" => %{
                    "type" => "array",
                    "items" => %{
                      "type" => "object",
                      "properties" => %{
                        "actor" => %{"type" => "string"},
                        "state" => %{"type" => "string"}
                      }
                    }
                  },
                  "notes" => %{"type" => "array", "items" => ref("LocalNoteSummary")}
                }
              })
          }
        },
        "patch" => %{
          "tags" => ["Authentication & Accounts"],
          "operationId" => "updateMe",
          "summary" => "Update current user's profile",
          "security" => session_csrf(),
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "properties" => %{
                    "display_name" => %{"type" => "string", "maxLength" => 80},
                    "bio" => %{"type" => "string", "maxLength" => 500},
                    "discoverable" => %{"type" => "boolean"},
                    "preferences" => %{"type" => "object"}
                  }
                }
              }
            }
          },
          "responses" => %{
            "200" =>
              json_resp("Profile updated.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["ok"]},
                  "user" => ref("LocalUser")
                }
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "422" => ref_resp("UnprocessableEntity")
          }
        }
      },
      "/v1/me/sync" => %{
        "post" => %{
          "tags" => ["Authentication & Accounts"],
          "operationId" => "syncSelfImport",
          "summary" => "Trigger immediate Fediverse OAuth self-import",
          "security" => session_csrf(),
          "responses" => %{
            "200" =>
              json_resp("Self-import completed.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["ok"]},
                  "user" => ref("LocalUser")
                }
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "502" => json_resp("Upstream sync failed.", ref("ErrorResponse"))
          }
        },
        "delete" => %{
          "tags" => ["Authentication & Accounts"],
          "operationId" => "disableSelfImport",
          "summary" => "Disable live daily Fediverse self-import and wipe stored OAuth token",
          "security" => session_csrf(),
          "responses" => %{
            "200" =>
              json_resp("Live self-import disabled.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["ok"]},
                  "user" => ref("LocalUser")
                }
              }),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "500" => ref_resp("InternalError")
          }
        }
      }
    }
  end

  # ---------------------------------------------------------------------------
  # Personal History & Curation
  # ---------------------------------------------------------------------------

  defp history_and_curation do
    %{
      "/v1/me/history" => %{
        "get" => %{
          "tags" => ["Personal History & Curation"],
          "operationId" => "listHistory",
          "summary" => "List current user's history",
          "security" => [%{"SessionCookie" => []}],
          "parameters" => [
            %{
              "name" => "kind",
              "in" => "query",
              "schema" => %{
                "type" => "string",
                "enum" => ["search", "graph", "bookmark", "dismiss", "approve"]
              }
            },
            %{
              "name" => "limit",
              "in" => "query",
              "schema" => %{
                "type" => "integer",
                "minimum" => 1,
                "maximum" => 200,
                "default" => 50
              }
            },
            %{
              "name" => "unique",
              "in" => "query",
              "description" => "Pass `true` or `1` to deduplicate items by label/query.",
              "schema" => %{"type" => "boolean"}
            }
          ],
          "responses" => %{
            "200" =>
              json_resp("History entries.", %{
                "type" => "object",
                "properties" => %{"items" => %{"type" => "array", "items" => ref("HistoryItem")}}
              }),
            "401" => ref_resp("Unauthorized")
          }
        },
        "post" => %{
          "tags" => ["Personal History & Curation"],
          "operationId" => "addHistory",
          "summary" => "Record a history entry",
          "security" => session_csrf(),
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "properties" => %{
                    "kind" => %{
                      "type" => "string",
                      "enum" => ["search", "graph", "bookmark", "dismiss", "approve"],
                      "default" => "bookmark"
                    },
                    "query" => %{"type" => "string"},
                    "actor" => %{"type" => "string"},
                    "metadata" => %{"type" => "object"}
                  }
                }
              }
            }
          },
          "responses" => %{
            "201" =>
              json_resp("History entry created.", %{
                "type" => "object",
                "properties" => %{"item" => ref("HistoryItem")}
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "422" => ref_resp("UnprocessableEntity")
          }
        },
        "delete" => %{
          "tags" => ["Personal History & Curation"],
          "operationId" => "clearHistory",
          "summary" => "Clear user history (all or by kind)",
          "security" => session_csrf(),
          "parameters" => [
            %{
              "name" => "kind",
              "in" => "query",
              "required" => false,
              "schema" => %{
                "type" => "string",
                "enum" => ["search", "graph", "bookmark", "dismiss", "approve"]
              }
            }
          ],
          "responses" => %{
            "200" => json_resp("History cleared.", status_ok_schema()),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden")
          }
        }
      },
      "/v1/me/history/{id}" => %{
        "delete" => %{
          "tags" => ["Personal History & Curation"],
          "operationId" => "deleteHistoryItem",
          "summary" => "Delete a single history entry",
          "security" => session_csrf(),
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer"}
            }
          ],
          "responses" => %{
            "200" => json_resp("Entry deleted.", status_ok_schema()),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden")
          }
        }
      },
      "/v1/me/bookmarks" => %{
        "post" => %{
          "tags" => ["Personal History & Curation"],
          "operationId" => "addBookmark",
          "summary" => "Add a bookmark (shortcut for kind=bookmark)",
          "security" => session_csrf(),
          "requestBody" => actor_body_schema(),
          "responses" => %{
            "201" =>
              json_resp("Bookmark created.", %{
                "type" => "object",
                "properties" => %{"item" => ref("HistoryItem")}
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "422" => ref_resp("UnprocessableEntity")
          }
        }
      },
      "/v1/me/approved" => %{
        "get" => %{
          "tags" => ["Personal History & Curation"],
          "operationId" => "listApprovedSuggestions",
          "summary" => "Export approved suggestions (amic-approved-suggestions/1)",
          "description" =>
            "Returns the signed-in user's local curated list of approved suggestions in a " <>
              "portable format suitable for backup or import into another Amic node.",
          "security" => [%{"SessionCookie" => []}],
          "responses" => %{
            "200" =>
              json_resp(
                "Portable approved-suggestions document.",
                ref("ApprovedSuggestionsDocument")
              ),
            "401" => ref_resp("Unauthorized")
          }
        },
        "post" => %{
          "tags" => ["Personal History & Curation"],
          "operationId" => "approveSuggestion",
          "summary" => "Approve a suggestion (local curation, not federated)",
          "security" => session_csrf(),
          "requestBody" => actor_body_schema(),
          "responses" => %{
            "201" =>
              json_resp("Suggestion approved.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["approved"]},
                  "item" => ref("HistoryItem")
                }
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "422" => ref_resp("UnprocessableEntity")
          }
        },
        "delete" => %{
          "tags" => ["Personal History & Curation"],
          "operationId" => "unapproveSuggestion",
          "summary" => "Remove an actor from the approved list",
          "security" => session_csrf(),
          "requestBody" => actor_body_schema(),
          "responses" => %{
            "200" =>
              json_resp("Suggestion removed.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["ok"]},
                  "actor" => %{"type" => "string", "format" => "uri"}
                }
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden")
          }
        }
      },
      "/v1/me/approved/note" => %{
        "patch" => %{
          "tags" => ["Personal History & Curation"],
          "operationId" => "setApprovedNote",
          "summary" => "Set or clear a personal note on an approved suggestion",
          "description" =>
            "Notes are strictly local (never published or federated) and travel with exports (max 2000 chars).",
          "security" => session_csrf(),
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "required" => ["actor"],
                  "properties" => %{
                    "actor" => %{"type" => "string"},
                    "note" => %{"type" => "string", "nullable" => true, "maxLength" => 2000}
                  }
                }
              }
            }
          },
          "responses" => %{
            "200" =>
              json_resp("Note updated.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["ok"]},
                  "item" => ref("HistoryItem")
                }
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "404" => ref_resp("NotFound"),
            "422" => ref_resp("UnprocessableEntity")
          }
        }
      },
      "/v1/me/approved/import" => %{
        "post" => %{
          "tags" => ["Personal History & Curation"],
          "operationId" => "importApprovedSuggestions",
          "summary" => "Merge an exported approved-suggestions document",
          "description" =>
            "Non-destructive merge: adds missing approvals and updates notes, never removing " <>
              "approvals already present on this server.",
          "security" => session_csrf(),
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{"schema" => ref("ApprovedSuggestionsDocument")}
            }
          },
          "responses" => %{
            "200" =>
              json_resp("Import summary.", %{
                "type" => "object",
                "required" => ["status", "added", "updated", "skipped"],
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["ok"]},
                  "added" => %{"type" => "integer"},
                  "updated" => %{"type" => "integer"},
                  "skipped" => %{"type" => "integer"}
                }
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden")
          }
        }
      }
    }
  end

  # ---------------------------------------------------------------------------
  # Per-User ActivityPub
  # ---------------------------------------------------------------------------

  defp per_user_activitypub do
    %{
      "/v1/me/follow" => %{
        "post" => %{
          "tags" => ["Per-User ActivityPub"],
          "operationId" => "followRemoteActor",
          "summary" => "Send a signed ActivityPub Follow to a remote actor",
          "security" => session_csrf(),
          "requestBody" => actor_body_schema(),
          "responses" => %{
            "202" =>
              json_resp("Follow activity queued.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["pending"]},
                  "actor" => %{"type" => "string", "format" => "uri"}
                }
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "422" => ref_resp("UnprocessableEntity")
          }
        },
        "delete" => %{
          "tags" => ["Per-User ActivityPub"],
          "operationId" => "unfollowRemoteActor",
          "summary" => "Send a signed ActivityPub Undo(Follow) to a remote actor",
          "security" => session_csrf(),
          "requestBody" => actor_body_schema(),
          "responses" => %{
            "200" =>
              json_resp("Undo(Follow) queued.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["ok"]},
                  "actor" => %{"type" => "string", "format" => "uri"}
                }
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden")
          }
        }
      },
      "/v1/me/notes" => %{
        "post" => %{
          "tags" => ["Per-User ActivityPub"],
          "operationId" => "publishNote",
          "summary" => "Publish a public ActivityPub Note",
          "description" =>
            "Stores the note and delivers `Create(Note)` to all accepted followers.",
          "security" => session_csrf(),
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "required" => ["content"],
                  "properties" => %{"content" => %{"type" => "string", "minLength" => 1}}
                }
              }
            }
          },
          "responses" => %{
            "201" =>
              json_resp("Note published.", %{
                "type" => "object",
                "properties" => %{"note" => ref("LocalNoteSummary")}
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "422" => ref_resp("UnprocessableEntity")
          }
        }
      },
      "/users/{username}" => %{
        "get" => %{
          "tags" => ["Per-User ActivityPub"],
          "operationId" => "getUserActor",
          "summary" => "Local user ActivityPub Person actor (content-negotiated)",
          "description" =>
            "Send `Accept: application/activity+json` (or `application/ld+json`) to receive the " <>
              "ActivityPub `Person` document (FEP-844e `generator.implements` is included only for " <>
              "authenticated sessions and requests are rate-limited); browsers requesting `text/html` receive the HTML profile page.",
          "security" => [%{}, %{"SessionCookie" => []}],
          "parameters" => [ref_param("UsernamePath")],
          "responses" => %{
            "200" => %{
              "description" => "ActivityPub Person document or HTML profile.",
              "content" => %{
                "application/activity+json" => %{"schema" => ref("PersonActor")},
                "text/html" => %{"schema" => %{"type" => "string"}}
              }
            },
            "404" => ref_resp("NotFound"),
            "429" => ref_resp("TooManyRequests")
          }
        }
      },
      "/users/{username}/inbox" => %{
        "post" => %{
          "tags" => ["Per-User ActivityPub"],
          "operationId" => "postUserInbox",
          "summary" => "Local user ActivityPub inbox",
          "description" =>
            "Requires a valid HTTP Signature. Handles `Follow` (auto-accepts), `Undo(Follow)`, " <>
              "`Accept(Follow)`, `Reject(Follow)`, and acknowledges `Create`/`Delete`/`Update`/`Like`/`Announce`.",
          "security" => [%{"HttpSignature" => []}],
          "parameters" => [ref_param("UsernamePath")],
          "requestBody" => %{
            "required" => true,
            "content" => %{"application/activity+json" => %{"schema" => ref("InboxActivity")}}
          },
          "responses" => %{
            "202" =>
              json_resp("Activity accepted.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string"},
                  "activity" => %{"type" => "string"}
                }
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "404" => ref_resp("NotFound")
          }
        }
      },
      "/users/{username}/outbox" =>
        user_collection_path("getUserOutbox", "Local user outbox collection"),
      "/users/{username}/followers" =>
        user_collection_path("getUserFollowers", "Local user accepted followers collection"),
      "/users/{username}/following" =>
        user_collection_path("getUserFollowing", "Local user accepted following collection"),
      "/users/{username}/statuses/{status_id}" => %{
        "get" => %{
          "tags" => ["Per-User ActivityPub"],
          "operationId" => "getUserNote",
          "summary" => "Fetch a local user's ActivityPub Note",
          "parameters" => [
            ref_param("UsernamePath"),
            %{
              "name" => "status_id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "string"}
            }
          ],
          "responses" => %{
            "200" => json_resp("ActivityPub Note object.", ref("ActivityPubNote")),
            "404" => ref_resp("NotFound")
          }
        }
      }
    }
  end

  defp user_collection_path(op_id, summary) do
    %{
      "get" => %{
        "tags" => ["Per-User ActivityPub"],
        "operationId" => op_id,
        "summary" => summary,
        "parameters" => [ref_param("UsernamePath")],
        "responses" => %{
          "200" => json_resp("ActivityStreams OrderedCollection.", ref("OrderedCollection")),
          "404" => ref_resp("NotFound")
        }
      }
    }
  end

  # ---------------------------------------------------------------------------
  # Admin
  # ---------------------------------------------------------------------------

  defp admin_paths do
    %{
      "/v1/admin/overview" => %{
        "get" => %{
          "tags" => ["Admin"],
          "operationId" => "getAdminOverview",
          "summary" => "Admin dashboard overview",
          "security" => [%{"SessionCookie" => []}],
          "responses" => %{
            "200" =>
              json_resp("Pending users, all users, and invite codes.", %{
                "type" => "object",
                "properties" => %{
                  "admin" => ref("LocalUser"),
                  "csrf_token" => %{"type" => "string"},
                  "pending_users" => %{"type" => "array", "items" => ref("AdminUser")},
                  "users" => %{"type" => "array", "items" => ref("AdminUser")},
                  "invites" => %{"type" => "array", "items" => ref("InviteCode")}
                }
              }),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden")
          }
        }
      },
      "/v1/admin/users/{id}/approve" =>
        admin_user_action("approveUser", "Approve a pending user"),
      "/v1/admin/users/{id}/reject" =>
        admin_user_action("rejectUser", "Reject a user registration"),
      "/v1/admin/users/{id}/suspend" =>
        admin_user_action("suspendUser", "Suspend a user account (cannot suspend self)"),
      "/v1/admin/invites" => %{
        "post" => %{
          "tags" => ["Admin"],
          "operationId" => "createInvite",
          "summary" => "Create an invite code",
          "security" => session_csrf(),
          "requestBody" => %{
            "required" => false,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "properties" => %{
                    "code" => %{"type" => "string"},
                    "max_uses" => %{
                      "type" => "integer",
                      "minimum" => 1,
                      "maximum" => 1000,
                      "default" => 1
                    },
                    "note" => %{"type" => "string"},
                    "expires_at" => %{"type" => "string", "format" => "date-time"}
                  }
                }
              }
            }
          },
          "responses" => %{
            "201" =>
              json_resp("Invite created.", %{
                "type" => "object",
                "properties" => %{"invite" => ref("InviteCode")}
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "422" => ref_resp("UnprocessableEntity")
          }
        }
      },
      "/v1/admin/invites/{id}" => %{
        "delete" => %{
          "tags" => ["Admin"],
          "operationId" => "revokeInvite",
          "summary" => "Revoke an invite code",
          "security" => session_csrf(),
          "parameters" => [
            %{
              "name" => "id",
              "in" => "path",
              "required" => true,
              "schema" => %{"type" => "integer"}
            }
          ],
          "responses" => %{
            "200" =>
              json_resp("Invite revoked.", %{
                "type" => "object",
                "properties" => %{"invite" => ref("InviteCode")}
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden"),
            "404" => ref_resp("NotFound")
          }
        }
      },
      "/v1/admin/crawl/seeds" => %{
        "post" => %{
          "tags" => ["Admin"],
          "operationId" => "enqueueCrawlSeeds",
          "summary" => "Enqueue batch seed crawls",
          "security" => session_csrf(),
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "properties" => %{
                    "seeds" => %{
                      "description" =>
                        "Newline/comma-separated handles or URIs, or array of strings.",
                      "oneOf" => [
                        %{"type" => "string"},
                        %{"type" => "array", "items" => %{"type" => "string"}}
                      ]
                    },
                    "max_depth" => %{"type" => "integer", "default" => 2},
                    "max_actors" => %{"type" => "integer", "default" => 100}
                  }
                }
              }
            }
          },
          "responses" => %{
            "202" =>
              json_resp("Seed crawls queued.", %{
                "type" => "object",
                "properties" => %{
                  "status" => %{"type" => "string", "enum" => ["accepted"]},
                  "total" => %{"type" => "integer"},
                  "queued_count" => %{"type" => "integer"},
                  "skipped_count" => %{"type" => "integer"},
                  "queued" => %{"type" => "array", "items" => %{"type" => "string"}},
                  "skipped" => %{"type" => "array", "items" => %{"type" => "string"}}
                }
              }),
            "400" => ref_resp("BadRequest"),
            "401" => ref_resp("Unauthorized"),
            "403" => ref_resp("Forbidden")
          }
        }
      }
    }
  end

  defp admin_user_action(op_id, summary) do
    %{
      "post" => %{
        "tags" => ["Admin"],
        "operationId" => op_id,
        "summary" => summary,
        "security" => session_csrf(),
        "parameters" => [
          %{
            "name" => "id",
            "in" => "path",
            "required" => true,
            "schema" => %{"type" => "integer"}
          }
        ],
        "responses" => %{
          "200" =>
            json_resp("User status updated.", %{
              "type" => "object",
              "properties" => %{
                "status" => %{"type" => "string", "enum" => ["ok"]},
                "user" => ref("AdminUser")
              }
            }),
          "400" => ref_resp("BadRequest"),
          "401" => ref_resp("Unauthorized"),
          "403" => ref_resp("Forbidden"),
          "404" => ref_resp("NotFound"),
          "422" => ref_resp("UnprocessableEntity")
        }
      }
    }
  end

  defp actor_body_schema do
    %{
      "required" => true,
      "content" => %{
        "application/json" => %{
          "schema" => %{
            "type" => "object",
            "required" => ["actor"],
            "properties" => %{
              "actor" => %{
                "type" => "string",
                "description" => "ActivityPub actor URI or Fediverse handle.",
                "example" => "https://fosstodon.example/users/bob"
              }
            }
          }
        }
      }
    }
  end

  defp session_csrf, do: [%{"SessionCookie" => [], "CsrfToken" => []}]

  defp status_ok_schema do
    %{
      "type" => "object",
      "required" => ["status"],
      "properties" => %{"status" => %{"type" => "string", "enum" => ["ok"]}}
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
