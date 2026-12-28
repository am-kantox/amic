defmodule AmicApi.AccountHandlers do
  @moduledoc """
  HTTP handlers for local user registration (invite codes & admin approval),
  authentication, personal history/bookmarks, per-user ActivityPub federation,
  and the admin panel API.
  """

  import Ecto.Query
  import Plug.Conn

  alias AmicApi.{ActorId, FediverseOAuth, Inbox, SeedCrawl, UserFederation}
  alias AmicApi.Plugs.{Session, Throttle, VerifySignature}
  alias AmicApi.Web.Pages
  alias AmicStore.{Accounts, Actor, InviteCode, LocalUser, Repo, UserHistory}

  # ---------------------------------------------------------------------------
  # WebFinger resolution for local users
  # ---------------------------------------------------------------------------

  @spec resolve_webfinger(String.t() | nil) :: {:ok, map()} | :not_found
  def resolve_webfinger(resource) when is_binary(resource) do
    host = String.downcase(UserFederation.host())
    base = UserFederation.base_url()

    username =
      cond do
        String.starts_with?(String.downcase(resource), "acct:") ->
          rest = String.slice(resource, 5..-1//1)

          case String.split(rest, "@") do
            [u, h] -> if String.downcase(h) == host, do: u, else: nil
            _ -> nil
          end

        String.starts_with?(resource, base <> "/users/") ->
          resource
          |> String.replace_prefix(base <> "/users/", "")
          |> String.trim_trailing("/")

        String.starts_with?(resource, base <> "/@") ->
          resource
          |> String.replace_prefix(base <> "/@", "")
          |> String.trim_trailing("/")

        true ->
          nil
      end

    case username && Accounts.get_active_by_username(username) do
      %LocalUser{} = user -> {:ok, UserFederation.webfinger_document(user)}
      _ -> :not_found
    end
  end

  def resolve_webfinger(_), do: :not_found

  # ---------------------------------------------------------------------------
  # Per-user ActivityPub endpoints
  # ---------------------------------------------------------------------------

  def serve_user_actor(conn, username) do
    case Accounts.get_active_by_username(username) do
      nil ->
        send_error(conn, 404, "not_found", "User not found.")

      %LocalUser{} = user ->
        if wants_activity_json?(conn) do
          conn = Throttle.call(conn, Throttle.init(scope: :fep_844e))

          if conn.halted do
            conn
          else
            case Session.require_user(conn) do
              {:ok, _current_user, _session} ->
                conn
                |> put_resp_content_type("application/activity+json")
                |> put_resp_header("cache-control", "private, no-store")
                |> put_resp_header("vary", "cookie")
                |> send_json(200, UserFederation.actor_document(user, include_fep_844e: true))

              {:error, :unauthorized} ->
                conn
                |> put_resp_content_type("application/activity+json")
                |> put_resp_header("vary", "cookie")
                |> send_json(200, UserFederation.actor_document(user, include_fep_844e: false))
            end
          end
        else
          notes = Accounts.list_notes(user, limit: 20)
          followers = length(Accounts.list_follows(user, "follower", state: "accepted"))
          following = length(Accounts.list_follows(user, "following", state: "accepted"))

          conn
          |> put_resp_content_type("text/html")
          |> send_resp(
            200,
            Pages.profile_html(user,
              notes: notes,
              followers: followers,
              following: following,
              handle: UserFederation.handle(user),
              actor_id: UserFederation.actor_id(user)
            )
          )
        end
    end
  end

  def serve_user_outbox(conn, username) do
    case Accounts.get_active_by_username(username) do
      nil -> send_error(conn, 404, "not_found", "User not found.")
      user -> send_json(conn, 200, UserFederation.outbox_collection(user))
    end
  end

  def serve_user_followers(conn, username) do
    case Accounts.get_active_by_username(username) do
      nil -> send_error(conn, 404, "not_found", "User not found.")
      user -> send_json(conn, 200, UserFederation.followers_collection(user))
    end
  end

  def serve_user_following(conn, username) do
    case Accounts.get_active_by_username(username) do
      nil -> send_error(conn, 404, "not_found", "User not found.")
      user -> send_json(conn, 200, UserFederation.following_collection(user))
    end
  end

  def serve_user_note(conn, username, status_id) do
    with %LocalUser{} = user <- Accounts.get_active_by_username(username),
         ap_id <- "#{UserFederation.actor_id(user)}/statuses/#{status_id}",
         note when not is_nil(note) <- Accounts.get_note_by_ap_id(ap_id) do
      send_json(conn, 200, UserFederation.note_object(user, note))
    else
      _ -> send_error(conn, 404, "not_found", "Note not found.")
    end
  end

  def handle_user_inbox(conn, username, verify_opts) do
    case Accounts.get_active_by_username(username) do
      nil ->
        send_error(conn, 404, "not_found", "User not found.")

      %LocalUser{} = user ->
        conn = VerifySignature.call(conn, VerifySignature.init(verify_opts))

        if conn.halted do
          conn
        else
          raw = conn.assigns[:raw_body] || ""
          signer = conn.assigns[:signer]
          inbox_opts = Application.get_env(:amic_api, :user_inbox_opts, [])

          with {:ok, activity} <- Inbox.parse(raw),
               {:ok, response} <- UserFederation.handle_inbox(user, signer, activity, inbox_opts) do
            send_json(conn, 202, response)
          else
            {:error, :invalid_json} ->
              send_error(conn, 400, "invalid_json", "Request body is not valid JSON.")

            {:error, :malformed_activity} ->
              send_error(conn, 400, "malformed_activity", "Activity must be a JSON object.")

            {:error, {:unsupported_activity, type}} ->
              send_error(conn, 400, "unsupported_activity", "Unsupported activity type: #{type}.")
          end
        end
    end
  end

  # ---------------------------------------------------------------------------
  # Auth: register, login, logout
  # ---------------------------------------------------------------------------

  def register(conn) do
    with {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body) do
      case Accounts.register(params) do
        {:ok, %LocalUser{status: "active"} = user} ->
          {:ok, raw_token, session} = Accounts.create_session(user)

          conn
          |> Session.put_session_cookie(raw_token)
          |> send_json(201, %{
            "status" => "active",
            "message" => "Account created and activated via invite code.",
            "user" => serialize_user(user),
            "csrf_token" => session.csrf_token
          })

        {:ok, %LocalUser{status: "pending"} = user} ->
          send_json(conn, 202, %{
            "status" => "pending",
            "message" =>
              "Registration received. An instance admin will review and approve your account.",
            "user" => serialize_user(user)
          })

        {:error, :invalid_password} ->
          send_error(conn, 400, "invalid_password", "Password must be at least 10 characters.")

        {:error, :invalid_invite_code} ->
          send_error(
            conn,
            400,
            "invalid_invite_code",
            "That invite code is invalid, expired, revoked, or already used."
          )

        {:error, %Ecto.Changeset{} = changeset} ->
          send_error(conn, 422, "validation_failed", format_changeset_errors(changeset))
      end
    else
      {:error, :invalid_json} ->
        send_error(conn, 400, "invalid_json", "Request body is not valid JSON.")
    end
  end

  def login(conn) do
    with {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body) do
      username = params["username"] || ""
      password = params["password"] || ""

      case Accounts.authenticate(username, password) do
        {:ok, user} ->
          {:ok, raw_token, session} = Accounts.create_session(user)

          conn
          |> Session.put_session_cookie(raw_token)
          |> send_json(200, %{
            "status" => "ok",
            "user" => serialize_user(user),
            "csrf_token" => session.csrf_token
          })

        {:error, :pending_approval} ->
          send_error(
            conn,
            403,
            "pending_approval",
            "Your account is awaiting admin approval."
          )

        {:error, :account_rejected} ->
          send_error(conn, 403, "account_rejected", "Your registration was not approved.")

        {:error, :account_suspended} ->
          send_error(conn, 403, "account_suspended", "This account has been suspended.")

        {:error, :invalid_credentials} ->
          send_error(conn, 401, "invalid_credentials", "Invalid username or password.")
      end
    else
      {:error, :invalid_json} ->
        send_error(conn, 400, "invalid_json", "Request body is not valid JSON.")
    end
  end

  def logout(conn) do
    with {:ok, _user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session) do
      raw_token = conn.cookies[Session.cookie_name()]
      Accounts.delete_session(raw_token)

      conn
      |> Session.clear_session_cookie()
      |> send_json(200, %{"status" => "ok"})
    else
      {:error, :unauthorized} ->
        conn |> Session.clear_session_cookie() |> send_json(200, %{"status" => "ok"})

      {:error, :invalid_csrf} ->
        send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
    end
  end

  @doc "Start a transparent Fediverse OAuth2 login flow."
  def fediverse_oauth_start(conn) do
    with {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body) do
      instance = params["instance"] || params["handle"] || ""
      return_to = params["return_to"] || "/account"

      case FediverseOAuth.start(instance, return_to: return_to) do
        {:ok, authorize_url} ->
          send_json(conn, 200, %{"authorize_url" => authorize_url})

        {:error, :invalid_instance} ->
          send_error(
            conn,
            400,
            "invalid_instance",
            "Enter a valid public Fediverse instance domain or handle (e.g. mastodon.social or @you@mastodon.social)."
          )

        {:error, _reason} ->
          send_error(
            conn,
            502,
            "oauth_registration_failed",
            "Could not start OAuth sign-in with that instance. Make sure it supports Mastodon-compatible OAuth."
          )
      end
    else
      {:error, :invalid_json} ->
        send_error(conn, 400, "invalid_json", "Request body is not valid JSON.")
    end
  end

  @doc "Complete a transparent Fediverse OAuth2 callback and set the session cookie."
  def fediverse_oauth_callback(conn) do
    params = Plug.Conn.fetch_query_params(conn).query_params
    code = params["code"]
    state = params["state"]
    oauth_error = params["error"]

    if is_binary(oauth_error) and oauth_error != "" do
      redirect_with_error(conn, "Authorization was cancelled or denied by your instance.")
    else
      case FediverseOAuth.complete(code, state) do
        {:ok, user, return_to} ->
          {:ok, raw_token, _session} = Accounts.create_session(user)

          conn
          |> Session.put_session_cookie(raw_token)
          |> put_resp_header("location", return_to)
          |> send_resp(302, "")

        {:error, :invalid_state} ->
          redirect_with_error(conn, "Sign-in session expired or invalid. Please try again.")

        {:error, :account_suspended} ->
          redirect_with_error(conn, "This account has been suspended.")

        {:error, :account_rejected} ->
          redirect_with_error(conn, "This account is not permitted to sign in.")

        {:error, _reason} ->
          redirect_with_error(conn, "Could not complete Fediverse sign-in. Please try again.")
      end
    end
  end

  defp redirect_with_error(conn, message) do
    location = "/login?error=" <> URI.encode_www_form(message)

    conn
    |> put_resp_header("location", location)
    |> send_resp(302, "")
  end

  # ---------------------------------------------------------------------------
  # Current user: profile, history, bookmarks, follows, notes
  # ---------------------------------------------------------------------------

  def me(conn) do
    case Session.require_user(conn) do
      {:ok, user, session} ->
        followers = Accounts.list_follows(user, "follower", state: "accepted")
        following = Accounts.list_follows(user, "following")
        notes = Accounts.list_notes(user, limit: 20)

        send_json(conn, 200, %{
          "authenticated" => true,
          "csrf_token" => session.csrf_token,
          "user" => serialize_user(user),
          "followers" => Enum.map(followers, & &1.remote_ap_id),
          "following" =>
            Enum.map(following, fn f -> %{"actor" => f.remote_ap_id, "state" => f.state} end),
          "notes" =>
            Enum.map(notes, fn n ->
              %{
                "id" => n.id,
                "ap_id" => n.ap_id,
                "content" => n.content,
                "published_at" => DateTime.to_iso8601(n.published_at)
              }
            end)
        })

      {:error, :unauthorized} ->
        send_json(conn, 200, %{"authenticated" => false, "user" => nil})
    end
  end

  def update_me(conn) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body),
         {:ok, updated} <- Accounts.update_profile(user, params) do
      send_json(conn, 200, %{"status" => "ok", "user" => serialize_user(updated)})
    else
      {:error, :unauthorized} ->
        send_error(conn, 401, "unauthorized", "Sign in required.")

      {:error, :invalid_csrf} ->
        send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")

      {:error, :invalid_json} ->
        send_error(conn, 400, "invalid_json", "Invalid JSON.")

      {:error, %Ecto.Changeset{} = cs} ->
        send_error(conn, 422, "validation_failed", format_changeset_errors(cs))
    end
  end

  def list_history(conn) do
    case Session.require_user(conn) do
      {:ok, user, _session} ->
        params = Plug.Conn.fetch_query_params(conn).query_params
        kind = params["kind"]
        limit = parse_limit(params["limit"], 50)
        unique? = params["unique"] in ["true", "1"]
        fetch_limit = if unique?, do: min(limit * 2, 200), else: limit
        items = Accounts.list_history(user, kind: kind, limit: fetch_limit, unique: unique?)
        labels = history_labels(items)
        serialized = Enum.map(items, &serialize_history(&1, Map.get(labels, &1.query)))

        serialized =
          if unique? do
            serialized
            |> Enum.uniq_by(&String.downcase(&1["label"] || &1["query"] || ""))
            |> Enum.take(limit)
          else
            serialized
          end

        send_json(conn, 200, %{"items" => serialized})

      {:error, :unauthorized} ->
        send_error(conn, 401, "unauthorized", "Sign in required.")
    end
  end

  def add_history(conn, forced_kind \\ nil) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body) do
      kind = forced_kind || params["kind"] || "bookmark"
      query = params["query"] || params["actor"] || ""
      metadata = if is_map(params["metadata"]), do: params["metadata"], else: %{}

      case Accounts.record_history(user, kind, query, metadata) do
        {:ok, entry} ->
          send_json(conn, 201, %{"item" => serialize_history(entry)})

        {:error, %Ecto.Changeset{} = cs} ->
          send_error(conn, 422, "validation_failed", format_changeset_errors(cs))
      end
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Sign in required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      {:error, :invalid_json} -> send_error(conn, 400, "invalid_json", "Invalid JSON.")
    end
  end

  def delete_history_item(conn, id_str) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session),
         {id, ""} <- Integer.parse(id_str) do
      Accounts.delete_history_item(user, id)
      send_json(conn, 200, %{"status" => "ok"})
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Sign in required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      _ -> send_error(conn, 400, "invalid_id", "Invalid history item id.")
    end
  end

  def clear_history(conn) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session) do
      params = Plug.Conn.fetch_query_params(conn).query_params
      Accounts.clear_history(user, params["kind"])
      send_json(conn, 200, %{"status" => "ok"})
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Sign in required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
    end
  end

  @doc """
  The suggestions `user` has approved, as a portable document.

  "Approved" is a local curation decision, not a federation act: nothing is sent
  to the approved actor's server. The list exists so a person can keep their
  picks and carry them to another Amic node — hence the `format` key, which lets
  an importer tell this apart from any other JSON it is handed.
  """
  def list_approved(conn) do
    case Session.require_user(conn) do
      {:ok, user, _session} ->
        items = Accounts.list_history(user, kind: "approve", limit: 500)
        send_json(conn, 200, approved_document(user, items))

      {:error, :unauthorized} ->
        send_error(conn, 401, "unauthorized", "Sign in required.")
    end
  end

  @doc "Approve a suggestion: add it to the signed-in user's local approved list."
  def approve_suggestion(conn) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body),
         {:ok, target} <- resolve_approved_target(params) do
      case Accounts.record_history(user, "approve", target, %{}) do
        {:ok, entry} ->
          send_json(conn, 201, %{"status" => "approved", "item" => serialize_history(entry)})

        {:error, %Ecto.Changeset{} = cs} ->
          send_error(conn, 422, "validation_failed", format_changeset_errors(cs))
      end
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Sign in required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      {:error, :invalid_json} -> send_error(conn, 400, "invalid_json", "Invalid JSON.")
      {:error, :invalid_actor} -> send_error(conn, 400, "invalid_actor", "Missing actor id.")
    end
  end

  @doc "Un-approve a suggestion: remove it from the signed-in user's approved list."
  def unapprove_suggestion(conn) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body),
         {:ok, target} <- resolve_approved_target(params) do
      Accounts.delete_history_entry(user, "approve", target)
      send_json(conn, 200, %{"status" => "ok", "actor" => target})
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Sign in required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      {:error, :invalid_json} -> send_error(conn, 400, "invalid_json", "Invalid JSON.")
      {:error, :invalid_actor} -> send_error(conn, 400, "invalid_actor", "Missing actor id.")
    end
  end

  # Accept whatever form the caller has to hand — an `actor` id, a `query`, or a
  # bare handle — and normalise it to the actor id the graph speaks in.
  defp resolve_approved_target(params) do
    raw = params["actor"] || params["query"] || ""

    case ActorId.resolve_id(raw) do
      <<_::utf8, _::binary>> = id -> {:ok, id}
      _ -> {:error, :invalid_actor}
    end
  end

  defp approved_document(%LocalUser{} = user, items) do
    labels = history_labels(items)

    %{
      "format" => "amic-approved-suggestions/1",
      "exportedAt" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "actor" => UserFederation.actor_id(user),
      "handle" => UserFederation.handle(user),
      "items" =>
        Enum.map(items, fn item ->
          %{
            "actor" => item.query,
            "handle" => Map.get(labels, item.query) || fallback_history_label(item.query),
            "note" => note_of(item),
            "approvedAt" => item.inserted_at && DateTime.to_iso8601(item.inserted_at)
          }
        end)
    }
  end

  defp note_of(%UserHistory{metadata: %{"note" => note}}) when is_binary(note), do: note
  defp note_of(_), do: nil

  @doc """
  Set or clear the note on one approved suggestion.

  A note is the person's own reminder about why they approved someone — it is
  never published and never federated, and it travels with the export so it
  survives a move to another server.
  """
  def set_approved_note(conn) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body),
         {:ok, target} <- resolve_approved_target(params) do
      note = params["note"]

      case Accounts.set_history_note(user, "approve", target, note) do
        {:ok, entry} ->
          send_json(conn, 200, %{"status" => "ok", "item" => serialize_history(entry)})

        {:error, :not_found} ->
          send_error(conn, 404, "not_found", "That actor is not on your approved list.")

        {:error, %Ecto.Changeset{} = cs} ->
          send_error(conn, 422, "validation_failed", format_changeset_errors(cs))
      end
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Sign in required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      {:error, :invalid_json} -> send_error(conn, 400, "invalid_json", "Invalid JSON.")
      {:error, :invalid_actor} -> send_error(conn, 400, "invalid_actor", "Missing actor id.")
    end
  end

  @doc """
  Merge an exported approved-suggestions document into the signed-in user's list.

  Merging rather than replacing: an import adds what is missing and updates the
  notes of what is already there, but never removes an approval the user made on
  this server. Replacing would make a stale export silently destructive.

  Entries whose actor id cannot be resolved are skipped and counted rather than
  failing the whole import — one bad line in a hand-edited file should not cost
  the other fifty.
  """
  def import_approved(conn) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body),
         {:ok, entries} <- approved_entries(params) do
      result =
        Enum.reduce(entries, %{added: 0, updated: 0, skipped: 0}, &import_entry(&1, &2, user))

      send_json(conn, 200, %{
        "status" => "ok",
        "added" => result.added,
        "updated" => result.updated,
        "skipped" => result.skipped
      })
    else
      {:error, :unauthorized} ->
        send_error(conn, 401, "unauthorized", "Sign in required.")

      {:error, :invalid_csrf} ->
        send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")

      {:error, :invalid_json} ->
        send_error(conn, 400, "invalid_json", "Invalid JSON.")

      {:error, :invalid_document} ->
        send_error(conn, 400, "invalid_document", "Expected an items list.")
    end
  end

  defp import_entry(entry, acc, user) do
    case resolve_approved_target(entry) do
      {:ok, target} ->
        existed? = MapSet.member?(approved_ids(user), target)
        metadata = entry_metadata(entry)

        case Accounts.record_history(user, "approve", target, metadata) do
          {:ok, _} -> bump(acc, if(existed?, do: :updated, else: :added))
          {:error, _} -> bump(acc, :skipped)
        end

      _ ->
        bump(acc, :skipped)
    end
  end

  defp bump(acc, key), do: Map.update!(acc, key, &(&1 + 1))

  defp approved_ids(user) do
    user |> Accounts.approved_actor_ids() |> MapSet.new()
  end

  # Only the note is imported — anything else in the entry is the exporter's
  # business and is not something this server should store.
  defp entry_metadata(entry) do
    case entry["note"] do
      note when is_binary(note) -> %{"note" => note}
      _ -> %{}
    end
  end

  defp approved_entries(%{"items" => items}) when is_list(items) do
    {:ok, Enum.filter(items, &is_map/1)}
  end

  defp approved_entries(_), do: {:error, :invalid_document}

  def follow_remote(conn) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body) do
      target = ActorId.resolve_id(params["actor"])
      deliver_opts = Application.get_env(:amic_api, :user_inbox_opts, [])

      case UserFederation.follow_remote(user, target, deliver_opts) do
        {:ok, _activity} ->
          send_json(conn, 202, %{"status" => "pending", "actor" => target})

        {:error, :unsafe_url} ->
          send_error(
            conn,
            400,
            "invalid_actor",
            "Actor must be a valid remote HTTPS URL or handle."
          )

        {:error, _} ->
          send_error(conn, 422, "follow_failed", "Could not follow actor.")
      end
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Sign in required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      {:error, :invalid_json} -> send_error(conn, 400, "invalid_json", "Invalid JSON.")
    end
  end

  def unfollow_remote(conn) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body) do
      target = ActorId.resolve_id(params["actor"])
      deliver_opts = Application.get_env(:amic_api, :user_inbox_opts, [])

      case UserFederation.unfollow_remote(user, target, deliver_opts) do
        :ok ->
          send_json(conn, 200, %{"status" => "ok", "actor" => target})

        {:error, :unsafe_url} ->
          send_error(
            conn,
            400,
            "invalid_actor",
            "Actor must be a valid remote HTTPS URL or handle."
          )
      end
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Sign in required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      {:error, :invalid_json} -> send_error(conn, 400, "invalid_json", "Invalid JSON.")
    end
  end

  def publish_note(conn) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body) do
      content = params["content"] || ""
      deliver_opts = Application.get_env(:amic_api, :user_inbox_opts, [])

      case UserFederation.publish_note(user, content, deliver_opts) do
        {:ok, note} ->
          send_json(conn, 201, %{
            "note" => %{
              "id" => note.id,
              "ap_id" => note.ap_id,
              "content" => note.content,
              "published_at" => DateTime.to_iso8601(note.published_at)
            }
          })

        {:error, %Ecto.Changeset{} = cs} ->
          send_error(conn, 422, "validation_failed", format_changeset_errors(cs))
      end
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Sign in required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      {:error, :invalid_json} -> send_error(conn, 400, "invalid_json", "Invalid JSON.")
    end
  end

  def sync_self_import(conn) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session) do
      case FediverseOAuth.sync_user(user) do
        {:ok, updated} ->
          send_json(conn, 200, %{"status" => "ok", "user" => serialize_user(updated)})

        {:error, :self_import_disabled} ->
          send_error(
            conn,
            400,
            "self_import_disabled",
            "Live self-import is disabled. Sign in with Fediverse again to re-enable it."
          )

        {:error, :token_revoked} ->
          send_error(
            conn,
            401,
            "token_revoked",
            "Your remote Fediverse token was revoked. Sign in with Fediverse again to reconnect."
          )

        {:error, _reason} ->
          send_error(
            conn,
            502,
            "sync_failed",
            "Could not sync from your Fediverse instance right now."
          )
      end
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Sign in required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
    end
  end

  def disable_self_import(conn) do
    with {:ok, user, session} <- Session.require_user(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, updated} <- Accounts.disable_self_import(user) do
      send_json(conn, 200, %{"status" => "ok", "user" => serialize_user(updated)})
    else
      {:error, :unauthorized} ->
        send_error(conn, 401, "unauthorized", "Sign in required.")

      {:error, :invalid_csrf} ->
        send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")

      {:error, _} ->
        send_error(conn, 500, "internal_error", "Could not disable live self-import.")
    end
  end

  # ---------------------------------------------------------------------------
  # Admin API
  # ---------------------------------------------------------------------------

  def admin_overview(conn) do
    case Session.require_admin(conn) do
      {:ok, admin, session} ->
        pending = Accounts.list_users(status: "pending")
        users = Accounts.list_users()
        invites = Accounts.list_invites()

        send_json(conn, 200, %{
          "admin" => serialize_user(admin),
          "csrf_token" => session.csrf_token,
          "pending_users" => Enum.map(pending, &serialize_admin_user/1),
          "users" => Enum.map(users, &serialize_admin_user/1),
          "invites" => Enum.map(invites, &serialize_invite/1)
        })

      {:error, :unauthorized} ->
        send_error(conn, 401, "unauthorized", "Admin sign in required.")

      {:error, :forbidden} ->
        send_error(conn, 403, "forbidden", "Admin privileges required.")
    end
  end

  def admin_user_action(conn, id_str, action) do
    with {:ok, admin, session} <- Session.require_admin(conn),
         :ok <- Session.verify_csrf(conn, session),
         {id, ""} <- Integer.parse(id_str) do
      result =
        case action do
          :approve -> Accounts.approve_user(id, admin)
          :reject -> Accounts.reject_user(id, admin)
          :suspend -> Accounts.suspend_user(id, admin)
        end

      case result do
        {:ok, user} ->
          send_json(conn, 200, %{"status" => "ok", "user" => serialize_admin_user(user)})

        {:error, :not_found} ->
          send_error(conn, 404, "not_found", "User not found.")

        {:error, :cannot_suspend_self} ->
          send_error(
            conn,
            400,
            "cannot_suspend_self",
            "You cannot suspend your own admin account."
          )

        {:error, _} ->
          send_error(conn, 422, "update_failed", "Could not update user status.")
      end
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Admin sign in required.")
      {:error, :forbidden} -> send_error(conn, 403, "forbidden", "Admin privileges required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      _ -> send_error(conn, 400, "invalid_id", "Invalid user id.")
    end
  end

  def admin_create_invite(conn) do
    with {:ok, admin, session} <- Session.require_admin(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_optional_json(body) do
      case Accounts.create_invite(admin, params) do
        {:ok, invite} ->
          send_json(conn, 201, %{"invite" => serialize_invite(invite)})

        {:error, %Ecto.Changeset{} = cs} ->
          send_error(conn, 422, "validation_failed", format_changeset_errors(cs))
      end
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Admin sign in required.")
      {:error, :forbidden} -> send_error(conn, 403, "forbidden", "Admin privileges required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      {:error, :invalid_json} -> send_error(conn, 400, "invalid_json", "Invalid JSON.")
    end
  end

  def admin_revoke_invite(conn, id_str) do
    with {:ok, _admin, session} <- Session.require_admin(conn),
         :ok <- Session.verify_csrf(conn, session),
         {id, ""} <- Integer.parse(id_str),
         {:ok, invite} <- Accounts.revoke_invite(id) do
      send_json(conn, 200, %{"invite" => serialize_invite(invite)})
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Admin sign in required.")
      {:error, :forbidden} -> send_error(conn, 403, "forbidden", "Admin privileges required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      {:error, :not_found} -> send_error(conn, 404, "not_found", "Invite code not found.")
      _ -> send_error(conn, 400, "invalid_id", "Invalid invite id.")
    end
  end

  def admin_enqueue_seeds(conn) do
    with {:ok, _admin, session} <- Session.require_admin(conn),
         :ok <- Session.verify_csrf(conn, session),
         {:ok, body, conn} <- read_body(conn),
         {:ok, params} <- decode_json(body) do
      raw = params["seeds"] || params["actors"] || ""

      opts =
        Keyword.merge(
          [
            max_depth: params["max_depth"] || 2,
            max_actors: params["max_actors"] || 100
          ],
          Application.get_env(:amic_api, :seed_crawl_opts, [])
        )

      summary = SeedCrawl.enqueue_all(raw, opts)

      send_json(conn, 202, %{
        "status" => "accepted",
        "total" => summary.total,
        "queued_count" => length(summary.queued),
        "skipped_count" => length(summary.skipped),
        "queued" => summary.queued,
        "skipped" => summary.skipped
      })
    else
      {:error, :unauthorized} -> send_error(conn, 401, "unauthorized", "Admin sign in required.")
      {:error, :forbidden} -> send_error(conn, 403, "forbidden", "Admin privileges required.")
      {:error, :invalid_csrf} -> send_error(conn, 403, "invalid_csrf", "Invalid CSRF token.")
      {:error, :invalid_json} -> send_error(conn, 400, "invalid_json", "Invalid JSON.")
    end
  end

  @doc "Record a graph lookup in history if a signed-in user made the request."
  def maybe_record_graph_history(conn, ap_id, extra \\ %{}) do
    case conn.assigns[:current_user] do
      %LocalUser{} = user ->
        _ = Accounts.record_history(user, "graph", ap_id, extra)
        :ok

      _ ->
        :ok
    end
  end

  # ---------------------------------------------------------------------------
  # Serialization & helpers
  # ---------------------------------------------------------------------------

  defp serialize_user(%LocalUser{} = u) do
    %{
      "id" => u.id,
      "username" => u.username,
      "display_name" => u.display_name || u.username,
      "bio" => u.bio || "",
      "role" => if(Accounts.admin?(u), do: "admin", else: u.role),
      "status" => u.status,
      "discoverable" => u.discoverable,
      "auth_provider" => u.auth_provider,
      "external_ap_id" => u.external_ap_id,
      "external_host" => u.external_host,
      "external_handle" => u.external_handle,
      "self_import_enabled" => u.self_import_enabled == true,
      "last_self_import_at" =>
        u.last_self_import_at && DateTime.to_iso8601(u.last_self_import_at),
      "last_self_import_error" => u.last_self_import_error,
      "handle" => u.external_handle || UserFederation.handle(u),
      "local_handle" => UserFederation.handle(u),
      "actor_id" => UserFederation.actor_id(u),
      "profile_url" => UserFederation.profile_url(u)
    }
  end

  defp serialize_admin_user(%LocalUser{} = u) do
    Map.merge(serialize_user(u), %{
      "registration_note" => u.registration_note,
      "invite_code_id" => u.invite_code_id,
      "approved_at" => u.approved_at && DateTime.to_iso8601(u.approved_at),
      "inserted_at" => u.inserted_at && DateTime.to_iso8601(u.inserted_at)
    })
  end

  defp serialize_invite(%InviteCode{} = i) do
    %{
      "id" => i.id,
      "code" => i.code,
      "max_uses" => i.max_uses,
      "uses_count" => i.uses_count,
      "note" => i.note,
      "active" => InviteCode.active?(i),
      "revoked_at" => i.revoked_at && DateTime.to_iso8601(i.revoked_at),
      "inserted_at" => i.inserted_at && DateTime.to_iso8601(i.inserted_at)
    }
  end

  defp serialize_history(%UserHistory{} = h, label \\ nil) do
    %{
      "id" => h.id,
      "kind" => h.kind,
      "query" => h.query,
      "label" => label || fallback_history_label(h.query),
      "metadata" => h.metadata,
      "inserted_at" => h.inserted_at && DateTime.to_iso8601(h.inserted_at)
    }
  end

  defp history_labels([]), do: %{}

  defp history_labels(items) do
    queries = items |> Enum.map(& &1.query) |> Enum.uniq()

    from(a in Actor,
      where: a.ap_id in ^queries,
      select: {a.ap_id, a.preferred_username, a.display_name, a.host}
    )
    |> Repo.all()
    |> Map.new(fn {ap_id, username, display_name, host} ->
      label =
        cond do
          is_binary(username) and username != "" and is_binary(host) and host != "" ->
            "@#{username}@#{host}"

          is_binary(display_name) and display_name != "" ->
            display_name

          true ->
            fallback_history_label(ap_id)
        end

      {ap_id, label}
    end)
  end

  defp fallback_history_label(query) when is_binary(query) do
    case ActorId.extract_handle(query) do
      {:ok, {host, user}} -> "@#{user}@#{host}"
      :error -> query
    end
  end

  defp fallback_history_label(other), do: to_string(other)

  defp wants_activity_json?(conn) do
    accept = conn |> get_req_header("accept") |> Enum.join(",") |> String.downcase()

    String.contains?(accept, "application/activity+json") or
      String.contains?(accept, "application/ld+json") or
      (String.contains?(accept, "application/json") and not String.contains?(accept, "text/html"))
  end

  defp decode_json(body) do
    case Jason.decode(body) do
      {:ok, %{} = map} -> {:ok, map}
      _ -> {:error, :invalid_json}
    end
  end

  defp decode_optional_json(""), do: {:ok, %{}}
  defp decode_optional_json(body), do: decode_json(body)

  defp format_changeset_errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {k, v}, acc ->
        String.replace(acc, "%{#{k}}", to_string(v))
      end)
    end)
    |> Enum.map_join("; ", fn {field, errs} -> "#{field} #{Enum.join(errs, ", ")}" end)
  end

  defp parse_limit(nil, default), do: default

  defp parse_limit(val, default) when is_binary(val) do
    case Integer.parse(val) do
      {n, _} when n > 0 -> min(n, 200)
      _ -> default
    end
  end

  defp send_json(conn, status, body) do
    send_resp(conn, status, Jason.encode!(body))
  end

  defp send_error(conn, status, code, message) do
    send_json(conn, status, %{"error" => code, "message" => message})
  end
end
