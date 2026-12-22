defmodule AmicStore.Accounts do
  @moduledoc """
  Local Fediverse accounts, invite codes, admin approvals, sessions, per-user
  history, follows, and notes.
  """

  import Ecto.Query

  alias AmicStore.{
    Crypto,
    FediverseOAuthApp,
    FediverseOAuthState,
    InviteCode,
    LocalUser,
    LocalUserFollow,
    LocalUserNote,
    Repo,
    UserHistory,
    UserSession
  }

  @min_password_length 10
  @session_ttl_seconds 60 * 60 * 24 * 30

  # ---------------------------------------------------------------------------
  # Registration & Authentication
  # ---------------------------------------------------------------------------

  @doc """
  Register a new local user.

  * When `invite_code` is provided and valid, the invite is consumed atomically
    and the user is immediately `"active"`.
  * When `invite_code` is absent/blank, the user is created with status
    `"pending"` and awaits approval on `/admin`.
  * When `invite_code` is provided but invalid, expired, revoked, or exhausted,
    returns `{:error, :invalid_invite_code}`.
  """
  @spec register(map(), keyword()) ::
          {:ok, LocalUser.t()}
          | {:error, :invalid_password | :invalid_invite_code | Ecto.Changeset.t()}
  def register(%{} = attrs, opts \\ []) do
    password = map_get(attrs, :password)

    if not is_binary(password) or String.length(password) < @min_password_length do
      {:error, :invalid_password}
    else
      invite_str = attrs |> map_get(:invite_code) |> normalize_blank()
      {private_pem, public_pem} = Keyword.get_lazy(opts, :keypair, &Crypto.generate_rsa_keypair/0)

      Repo.transaction(fn ->
        {status, invite_id, approved_at} =
          case invite_str do
            nil ->
              {"pending", nil, nil}

            code ->
              case consume_invite_in_tx(code) do
                {:ok, invite} ->
                  {"active", invite.id, now_utc()}

                {:error, reason} ->
                  Repo.rollback(reason)
              end
          end

        user_attrs = %{
          username: map_get(attrs, :username),
          display_name: normalize_blank(map_get(attrs, :display_name)),
          bio: normalize_blank(map_get(attrs, :bio)),
          registration_note:
            normalize_blank(map_get(attrs, :registration_note) || map_get(attrs, :note)),
          password_hash: Crypto.hash_password(password),
          role: "user",
          status: status,
          invite_code_id: invite_id,
          approved_at: approved_at,
          public_key_pem: public_pem,
          encrypted_private_key: Crypto.encrypt_key(private_pem),
          discoverable: map_get_default(attrs, :discoverable, true)
        }

        case %LocalUser{} |> LocalUser.registration_changeset(user_attrs) |> Repo.insert() do
          {:ok, user} -> user
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)
    end
  end

  @doc """
  Create (or bootstrap) an active admin user directly (used by CLI / release task).
  """
  @spec create_admin(String.t(), String.t(), keyword()) ::
          {:ok, LocalUser.t()} | {:error, :invalid_password | Ecto.Changeset.t()}
  def create_admin(username, password, opts \\ [])
      when is_binary(username) and is_binary(password) do
    if String.length(password) < @min_password_length do
      {:error, :invalid_password}
    else
      {private_pem, public_pem} = Keyword.get_lazy(opts, :keypair, &Crypto.generate_rsa_keypair/0)

      %LocalUser{}
      |> LocalUser.registration_changeset(%{
        username: username,
        display_name: Keyword.get(opts, :display_name, username),
        password_hash: Crypto.hash_password(password),
        role: "admin",
        status: "active",
        approved_at: now_utc(),
        public_key_pem: public_pem,
        encrypted_private_key: Crypto.encrypt_key(private_pem)
      })
      |> Repo.insert()
    end
  end

  @doc """
  Authenticate a user by username and password.

  Returns `{:ok, user}` only for `"active"` accounts.
  """
  @spec authenticate(String.t(), String.t()) ::
          {:ok, LocalUser.t()}
          | {:error,
             :invalid_credentials | :pending_approval | :account_rejected | :account_suspended}
  def authenticate(username, password) when is_binary(username) and is_binary(password) do
    case get_by_username(username) do
      nil ->
        # Mitigate timing differences when username doesn't exist.
        _ =
          Crypto.verify_password(
            password,
            "pbkdf2_sha256$1000$AAAAAAAAAAAAAAAAAAAAAA==$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
          )

        {:error, :invalid_credentials}

      %LocalUser{} = user ->
        if Crypto.verify_password(password, user.password_hash) do
          case user.status do
            "active" -> {:ok, user}
            "pending" -> {:error, :pending_approval}
            "rejected" -> {:error, :account_rejected}
            "suspended" -> {:error, :account_suspended}
          end
        else
          {:error, :invalid_credentials}
        end
    end
  end

  def authenticate(_, _), do: {:error, :invalid_credentials}

  @doc "Decrypt a local user's RSA private key PEM."
  @spec decrypt_private_key(LocalUser.t()) :: {:ok, String.t()} | {:error, :decryption_failed}
  def decrypt_private_key(%LocalUser{encrypted_private_key: blob}) do
    Crypto.decrypt_key(blob)
  end

  # ---------------------------------------------------------------------------
  # Live daily OAuth self-import state & encrypted token storage
  # ---------------------------------------------------------------------------

  @doc "Enable live daily self-import for `user` and store the encrypted OAuth token."
  @spec enable_self_import(LocalUser.t(), String.t()) ::
          {:ok, LocalUser.t()} | {:error, Ecto.Changeset.t()}
  def enable_self_import(%LocalUser{} = user, access_token) when is_binary(access_token) do
    user
    |> LocalUser.self_import_changeset(%{
      self_import_enabled: true,
      encrypted_oauth_token: Crypto.encrypt_key(access_token),
      last_self_import_error: nil
    })
    |> Repo.update()
  end

  @doc "Disable live self-import and wipe any stored encrypted OAuth token."
  @spec disable_self_import(LocalUser.t(), String.t() | nil) ::
          {:ok, LocalUser.t()} | {:error, Ecto.Changeset.t()}
  def disable_self_import(%LocalUser{} = user, error_reason \\ nil) do
    user
    |> LocalUser.self_import_changeset(%{
      self_import_enabled: false,
      encrypted_oauth_token: nil,
      last_self_import_error: error_reason
    })
    |> Repo.update()
  end

  @doc "Record a completed self-import timestamp (clears any previous error)."
  @spec mark_self_import_synced(LocalUser.t(), DateTime.t() | nil) ::
          {:ok, LocalUser.t()} | {:error, Ecto.Changeset.t()}
  def mark_self_import_synced(%LocalUser{} = user, at \\ nil) do
    user
    |> LocalUser.self_import_changeset(%{
      last_self_import_at: at || now_utc(),
      last_self_import_error: nil
    })
    |> Repo.update()
  end

  @doc "Decrypt a user's stored OAuth access token for daily self-import."
  @spec decrypt_oauth_token(LocalUser.t()) ::
          {:ok, String.t()} | {:error, :no_token | :decryption_failed}
  def decrypt_oauth_token(%LocalUser{encrypted_oauth_token: nil}), do: {:error, :no_token}

  def decrypt_oauth_token(%LocalUser{encrypted_oauth_token: blob}) when is_binary(blob) do
    Crypto.decrypt_key(blob)
  end

  @doc """
  Return active users whose live self-import is enabled and due for a daily sync
  (never synced or last synced more than `:interval_seconds` ago, default 23h).
  """
  @spec list_due_self_import_users(keyword()) :: [LocalUser.t()]
  def list_due_self_import_users(opts \\ []) do
    interval = Keyword.get(opts, :interval_seconds, 23 * 3_600)
    cutoff = DateTime.add(now_utc(), -interval, :second)

    Repo.all(
      from(u in LocalUser,
        where:
          u.status == "active" and
            u.self_import_enabled == true and
            not is_nil(u.encrypted_oauth_token) and
            (is_nil(u.last_self_import_at) or u.last_self_import_at <= ^cutoff),
        order_by: [asc_nulls_first: u.last_self_import_at, asc: u.id]
      )
    )
  end

  # ---------------------------------------------------------------------------
  # Federated (OAuth2) sign-in & transparent account provisioning
  # ---------------------------------------------------------------------------

  @oauth_state_ttl_seconds 600

  @doc "Whether `handle` is configured in `:amic_store, :admin_handles` (`AMIC_ADMIN_HANDLES`)."
  @spec admin_handle?(String.t() | nil) :: boolean()
  def admin_handle?(handle) when is_binary(handle) do
    normalized = handle |> String.trim() |> String.trim_leading("@") |> String.downcase()

    if normalized == "" do
      false
    else
      configured =
        Enum.map(
          Application.get_env(:amic_store, :admin_handles, []),
          &(&1 |> String.trim() |> String.trim_leading("@") |> String.downcase())
        )

      normalized in configured
    end
  end

  def admin_handle?(_), do: false

  @doc "Whether `user` has admin privileges (either stored `role == \"admin\"` or via `AMIC_ADMIN_HANDLES`)."
  @spec admin?(LocalUser.t() | nil) :: boolean()
  def admin?(%LocalUser{role: "admin"}), do: true

  def admin?(%LocalUser{auth_provider: "fediverse", external_handle: handle}) do
    admin_handle?(handle)
  end

  def admin?(_), do: false

  @doc """
  Find an existing account linked to `external_ap_id` or transparently provision
  an active `LocalUser` for a remote Fediverse identity verified via OAuth2.
  """
  @spec find_or_create_federated_user(map(), keyword()) ::
          {:ok, LocalUser.t()}
          | {:error,
             :account_suspended | :account_rejected | :pending_approval | Ecto.Changeset.t()}
  def find_or_create_federated_user(
        %{external_ap_id: external_ap_id, host: host, username: remote_username} = info,
        opts \\ []
      )
      when is_binary(external_ap_id) and is_binary(host) and is_binary(remote_username) do
    external_handle = "@#{remote_username}@#{String.downcase(host)}"
    desired_role = if admin_handle?(external_handle), do: "admin", else: "user"

    case Repo.get_by(LocalUser, external_ap_id: external_ap_id) do
      %LocalUser{status: "active"} = user ->
        if desired_role == "admin" and user.role != "admin" do
          user |> LocalUser.status_changeset(%{role: "admin"}) |> Repo.update()
        else
          {:ok, user}
        end

      %LocalUser{status: "suspended"} ->
        {:error, :account_suspended}

      %LocalUser{status: "rejected"} ->
        {:error, :account_rejected}

      %LocalUser{status: "pending"} ->
        {:error, :pending_approval}

      nil ->
        local_username = pick_unique_username(remote_username, host)

        {private_pem, public_pem} =
          Keyword.get_lazy(opts, :keypair, &Crypto.generate_rsa_keypair/0)

        attrs = %{
          username: local_username,
          display_name: normalize_blank(Map.get(info, :display_name)) || remote_username,
          bio: normalize_blank(Map.get(info, :bio)),
          password_hash: Crypto.hash_password(Crypto.random_token(32)),
          role: desired_role,
          status: "active",
          approved_at: now_utc(),
          public_key_pem: public_pem,
          encrypted_private_key: Crypto.encrypt_key(private_pem),
          discoverable: true,
          auth_provider: "fediverse",
          external_ap_id: external_ap_id,
          external_host: String.downcase(host),
          external_handle: external_handle
        }

        %LocalUser{}
        |> LocalUser.registration_changeset(attrs)
        |> Repo.insert()
    end
  end

  @spec get_oauth_app(String.t(), String.t()) :: FediverseOAuthApp.t() | nil
  def get_oauth_app(host, redirect_uri) do
    Repo.get_by(FediverseOAuthApp, host: String.downcase(host), redirect_uri: redirect_uri)
  end

  @spec save_oauth_app(map()) :: {:ok, FediverseOAuthApp.t()} | {:error, Ecto.Changeset.t()}
  def save_oauth_app(%{
        host: host,
        client_id: client_id,
        client_secret: client_secret,
        redirect_uri: redirect_uri,
        scopes: scopes
      }) do
    %FediverseOAuthApp{}
    |> FediverseOAuthApp.changeset(%{
      host: String.downcase(host),
      client_id: client_id,
      encrypted_client_secret: Crypto.encrypt_key(client_secret),
      redirect_uri: redirect_uri,
      scopes: scopes
    })
    |> Repo.insert(
      on_conflict: [
        set: [
          client_id: client_id,
          encrypted_client_secret: Crypto.encrypt_key(client_secret),
          scopes: scopes,
          updated_at: now_utc()
        ]
      ],
      conflict_target: [:host, :redirect_uri],
      returning: true
    )
  end

  @spec decrypt_oauth_secret(FediverseOAuthApp.t()) ::
          {:ok, String.t()} | {:error, :decryption_failed}
  def decrypt_oauth_secret(%FediverseOAuthApp{encrypted_client_secret: blob}) do
    Crypto.decrypt_key(blob)
  end

  @spec create_oauth_state(String.t(), keyword()) ::
          {:ok, String.t(), FediverseOAuthState.t()} | {:error, Ecto.Changeset.t()}
  def create_oauth_state(host, opts \\ []) do
    raw_state = Crypto.random_token(32)
    ttl = Keyword.get(opts, :ttl_seconds, @oauth_state_ttl_seconds)
    expires_at = DateTime.add(now_utc(), ttl, :second)

    attrs = %{
      state_hash: Crypto.hash_token(raw_state),
      host: String.downcase(host),
      return_to: Keyword.get(opts, :return_to),
      expires_at: expires_at
    }

    case %FediverseOAuthState{} |> FediverseOAuthState.changeset(attrs) |> Repo.insert() do
      {:ok, record} -> {:ok, raw_state, record}
      {:error, cs} -> {:error, cs}
    end
  end

  @spec consume_oauth_state(String.t() | nil) ::
          {:ok, FediverseOAuthState.t()} | {:error, :invalid_state}
  def consume_oauth_state(<<_::utf8, _::binary>> = raw_state) do
    hash = Crypto.hash_token(raw_state)
    now = now_utc()

    Repo.transaction(fn ->
      case Repo.one(
             from(s in FediverseOAuthState,
               where: s.state_hash == ^hash and s.expires_at > ^now,
               lock: "FOR UPDATE"
             )
           ) do
        nil ->
          Repo.rollback(:invalid_state)

        record ->
          Repo.delete!(record)
          record
      end
    end)
  end

  def consume_oauth_state(_), do: {:error, :invalid_state}

  defp pick_unique_username(remote_username, host) do
    base = sanitize_username(remote_username)

    host_slug =
      host |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "_") |> String.trim("_")

    candidates = [
      base,
      truncate_username("#{base}_#{host_slug}"),
      truncate_username("#{base}_#{Base.encode16(:crypto.strong_rand_bytes(3), case: :lower)}")
    ]

    Enum.find(candidates, fn cand ->
      String.length(cand) >= 3 and
        not LocalUser.reserved_username?(cand) and
        is_nil(get_by_username(cand))
    end) ||
      "u_" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
  end

  defp sanitize_username(raw) do
    cleaned =
      raw
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9_]/, "_")
      |> String.replace(~r/^_+/, "")
      |> truncate_username()

    cond do
      cleaned == "" -> "user"
      String.length(cleaned) < 3 -> String.pad_trailing(cleaned, 3, "0")
      true -> cleaned
    end
  end

  defp truncate_username(str), do: String.slice(str, 0, 30)

  # ---------------------------------------------------------------------------
  # Lookups
  # ---------------------------------------------------------------------------

  @spec get_user(integer()) :: LocalUser.t() | nil
  def get_user(id) when is_integer(id), do: Repo.get(LocalUser, id)
  def get_user(_), do: nil

  @spec get_by_username(String.t()) :: LocalUser.t() | nil
  def get_by_username(username) when is_binary(username) do
    down = username |> String.trim() |> String.downcase()

    if down == "" do
      nil
    else
      Repo.one(from(u in LocalUser, where: fragment("lower(?)", u.username) == ^down, limit: 1))
    end
  end

  def get_by_username(_), do: nil

  @spec get_active_by_username(String.t()) :: LocalUser.t() | nil
  def get_active_by_username(username) when is_binary(username) do
    case get_by_username(username) do
      %LocalUser{status: "active"} = user -> user
      _ -> nil
    end
  end

  def get_active_by_username(_), do: nil

  @spec update_profile(LocalUser.t(), map()) ::
          {:ok, LocalUser.t()} | {:error, Ecto.Changeset.t()}
  def update_profile(%LocalUser{} = user, attrs) do
    user |> LocalUser.profile_changeset(attrs) |> Repo.update()
  end

  # ---------------------------------------------------------------------------
  # Sessions
  # ---------------------------------------------------------------------------

  @doc "Create a new session for `user`. Returns `{:ok, raw_token, session}`."
  @spec create_session(LocalUser.t(), keyword()) ::
          {:ok, String.t(), UserSession.t()} | {:error, Ecto.Changeset.t()}
  def create_session(%LocalUser{id: user_id}, opts \\ []) do
    ttl = Keyword.get(opts, :ttl_seconds, @session_ttl_seconds)
    raw_token = Crypto.random_token(32)
    csrf_token = Crypto.random_token(24)
    now = now_utc()
    expires_at = DateTime.add(now, ttl, :second)

    attrs = %{
      user_id: user_id,
      token_hash: Crypto.hash_token(raw_token),
      csrf_token: csrf_token,
      expires_at: expires_at,
      last_seen_at: now
    }

    case %UserSession{} |> UserSession.changeset(attrs) |> Repo.insert() do
      {:ok, session} -> {:ok, raw_token, session}
      {:error, changeset} -> {:error, changeset}
    end
  end

  @doc "Look up an active, non-expired session and its active user by raw cookie token."
  @spec get_session(String.t() | nil) :: {:ok, UserSession.t(), LocalUser.t()} | :error
  def get_session(<<_::utf8, _::binary>> = raw_token) do
    hash = Crypto.hash_token(raw_token)
    now = now_utc()

    query =
      from(s in UserSession,
        join: u in assoc(s, :user),
        where: s.token_hash == ^hash and s.expires_at > ^now and u.status == "active",
        preload: [user: u],
        limit: 1
      )

    case Repo.one(query) do
      %UserSession{user: %LocalUser{} = user} = session -> {:ok, session, user}
      _ -> :error
    end
  end

  def get_session(_), do: :error

  @doc "Revoke a session by raw cookie token."
  @spec delete_session(String.t() | nil) :: :ok
  def delete_session(<<_::utf8, _::binary>> = raw_token) do
    hash = Crypto.hash_token(raw_token)
    Repo.delete_all(from(s in UserSession, where: s.token_hash == ^hash))
    :ok
  end

  def delete_session(_), do: :ok

  # ---------------------------------------------------------------------------
  # Admin: approvals, users, invite codes
  # ---------------------------------------------------------------------------

  @spec list_users(keyword()) :: [LocalUser.t()]
  def list_users(opts \\ []) do
    status = Keyword.get(opts, :status)

    query =
      from(u in LocalUser,
        order_by: [desc: u.inserted_at, desc: u.id]
      )

    query = if status, do: from(u in query, where: u.status == ^status), else: query
    Repo.all(query)
  end

  @spec approve_user(integer(), LocalUser.t()) ::
          {:ok, LocalUser.t()} | {:error, :not_found | Ecto.Changeset.t()}
  def approve_user(user_id, %LocalUser{id: admin_id}) do
    case Repo.get(LocalUser, user_id) do
      nil ->
        {:error, :not_found}

      user ->
        user
        |> LocalUser.status_changeset(%{
          status: "active",
          approved_by_id: admin_id,
          approved_at: now_utc()
        })
        |> Repo.update()
    end
  end

  @spec reject_user(integer(), LocalUser.t()) ::
          {:ok, LocalUser.t()} | {:error, :not_found | Ecto.Changeset.t()}
  def reject_user(user_id, %LocalUser{id: admin_id}) do
    case Repo.get(LocalUser, user_id) do
      nil ->
        {:error, :not_found}

      user ->
        Repo.delete_all(from(s in UserSession, where: s.user_id == ^user.id))

        user
        |> LocalUser.status_changeset(%{status: "rejected", approved_by_id: admin_id})
        |> Repo.update()
    end
  end

  @spec suspend_user(integer(), LocalUser.t()) ::
          {:ok, LocalUser.t()} | {:error, :not_found | :cannot_suspend_self | Ecto.Changeset.t()}
  def suspend_user(user_id, %LocalUser{id: admin_id}) when user_id == admin_id do
    {:error, :cannot_suspend_self}
  end

  def suspend_user(user_id, %LocalUser{}) do
    case Repo.get(LocalUser, user_id) do
      nil ->
        {:error, :not_found}

      user ->
        Repo.delete_all(from(s in UserSession, where: s.user_id == ^user.id))

        user
        |> LocalUser.status_changeset(%{status: "suspended"})
        |> Repo.update()
    end
  end

  @spec create_invite(LocalUser.t() | nil, map()) ::
          {:ok, InviteCode.t()} | {:error, Ecto.Changeset.t()}
  def create_invite(admin, attrs \\ %{}) do
    code =
      case normalize_blank(map_get(attrs, :code)) do
        nil -> generate_invite_code()
        custom -> custom
      end

    max_uses = parse_pos_int(map_get(attrs, :max_uses), 1)
    note = normalize_blank(map_get(attrs, :note))

    %InviteCode{}
    |> InviteCode.changeset(%{
      code: code,
      created_by_id: admin && admin.id,
      max_uses: max_uses,
      note: note,
      expires_at: map_get(attrs, :expires_at)
    })
    |> Repo.insert()
  end

  @spec revoke_invite(integer()) :: {:ok, InviteCode.t()} | {:error, :not_found}
  def revoke_invite(invite_id) do
    case Repo.get(InviteCode, invite_id) do
      nil ->
        {:error, :not_found}

      invite ->
        invite
        |> InviteCode.changeset(%{revoked_at: now_utc()})
        |> Repo.update()
    end
  end

  @spec list_invites() :: [InviteCode.t()]
  def list_invites do
    Repo.all(from(i in InviteCode, order_by: [desc: i.inserted_at, desc: i.id]))
  end

  # ---------------------------------------------------------------------------
  # Per-user history (searches, graphs, bookmarks, dismissals)
  # ---------------------------------------------------------------------------

  @doc """
  Add `query` to `user`'s list of `kind` entries.

  Idempotent for the curated kinds (`approve`): approving an actor twice is a
  no-op rather than a duplicate row, because the approved list is a set the
  user maintains rather than an append-only log.
  """
  @spec record_history(LocalUser.t(), String.t(), String.t(), map()) ::
          {:ok, UserHistory.t()} | {:error, Ecto.Changeset.t()}
  def record_history(%LocalUser{id: user_id}, kind, query, metadata \\ %{}) do
    trimmed = String.trim(query)

    if idempotent_kind?(kind) do
      upsert_history(user_id, kind, trimmed, metadata || %{})
    else
      insert_history(user_id, kind, trimmed, metadata || %{})
    end
  end

  defp idempotent_kind?(kind), do: kind == "approve"

  # Merging rather than replacing is what makes re-approving an actor with a
  # note non-destructive: the note the user already wrote survives unless the
  # new metadata carries one of its own.
  defp upsert_history(user_id, kind, query, metadata) do
    case Repo.get_by(UserHistory, user_id: user_id, kind: kind, query: query) do
      %UserHistory{} = existing ->
        merged = Map.merge(existing.metadata || %{}, metadata || %{})

        if merged == (existing.metadata || %{}) do
          {:ok, existing}
        else
          existing
          |> UserHistory.changeset(%{metadata: merged})
          |> Repo.update()
        end

      nil ->
        insert_history(user_id, kind, query, metadata)
    end
  end

  defp insert_history(user_id, kind, query, metadata) do
    %UserHistory{}
    |> UserHistory.changeset(%{user_id: user_id, kind: kind, query: query, metadata: metadata})
    |> Repo.insert()
  end

  @doc """
  Set (or clear) the note on one of `user`'s approved suggestions.

  Returns `{:error, :not_found}` when the actor is not on the list — a note is
  an annotation on an approval, not a way to create one.
  """
  @spec set_history_note(LocalUser.t(), String.t(), String.t(), String.t() | nil) ::
          {:ok, UserHistory.t()} | {:error, :not_found | Ecto.Changeset.t()}
  def set_history_note(%LocalUser{id: user_id}, kind, query, note) do
    case Repo.get_by(UserHistory, user_id: user_id, kind: kind, query: String.trim(query)) do
      nil ->
        {:error, :not_found}

      %UserHistory{} = entry ->
        metadata = put_note(entry.metadata || %{}, note)

        entry
        |> UserHistory.changeset(%{metadata: metadata})
        |> Repo.update()
    end
  end

  # A blank note is stored as an absent one, so `metadata` does not accumulate
  # empty strings that would then be exported as if they meant something.
  defp put_note(metadata, note) do
    case normalize_blank(note) do
      nil -> Map.delete(metadata, "note")
      trimmed -> Map.put(metadata, "note", trimmed)
    end
  end

  @doc """
  The actor ids `user` has approved, newest first.

  A convenience wrapper over `list_history/2` for the callers that need only the
  ids — the graph page, which renders a +/- button per actor and must know which
  side of the toggle each one is on.
  """
  @spec approved_actor_ids(LocalUser.t()) :: [String.t()]
  def approved_actor_ids(%LocalUser{} = user) do
    user
    |> list_history(kind: "approve", limit: 500)
    |> Enum.map(& &1.query)
  end

  @doc "Remove `query` from `user`'s list of `kind` entries."
  @spec delete_history_entry(LocalUser.t(), String.t(), String.t()) :: :ok
  def delete_history_entry(%LocalUser{id: user_id}, kind, query) do
    Repo.delete_all(
      from(h in UserHistory,
        where: h.user_id == ^user_id and h.kind == ^kind and h.query == ^String.trim(query)
      )
    )

    :ok
  end

  @spec list_history(LocalUser.t(), keyword()) :: [UserHistory.t()]
  def list_history(%LocalUser{id: user_id}, opts \\ []) do
    limit = Keyword.get(opts, :limit, 50)
    kind = Keyword.get(opts, :kind)
    unique? = Keyword.get(opts, :unique, false)

    base = from(h in UserHistory, where: h.user_id == ^user_id)
    base = if kind, do: from(h in base, where: h.kind == ^kind), else: base

    query =
      if unique? do
        latest_per_query =
          from(h in base,
            distinct: [h.query],
            order_by: [asc: h.query, desc: h.inserted_at, desc: h.id]
          )

        from(h in subquery(latest_per_query),
          order_by: [desc: h.inserted_at, desc: h.id],
          limit: ^limit
        )
      else
        from(h in base,
          order_by: [desc: h.inserted_at, desc: h.id],
          limit: ^limit
        )
      end

    Repo.all(query)
  end

  @spec delete_history_item(LocalUser.t(), integer()) :: :ok
  def delete_history_item(%LocalUser{id: user_id}, id) do
    Repo.delete_all(from(h in UserHistory, where: h.id == ^id and h.user_id == ^user_id))
    :ok
  end

  @spec clear_history(LocalUser.t(), String.t() | nil) :: :ok
  def clear_history(%LocalUser{id: user_id}, kind \\ nil) do
    query = from(h in UserHistory, where: h.user_id == ^user_id)
    query = if kind, do: from(h in query, where: h.kind == ^kind), else: query
    Repo.delete_all(query)
    :ok
  end

  # ---------------------------------------------------------------------------
  # Per-user ActivityPub follows & notes
  # ---------------------------------------------------------------------------

  @spec upsert_follow(LocalUser.t(), String.t(), String.t(), keyword()) ::
          {:ok, LocalUserFollow.t()} | {:error, Ecto.Changeset.t()}
  def upsert_follow(%LocalUser{id: user_id}, direction, remote_ap_id, opts \\ []) do
    state = Keyword.get(opts, :state, "accepted")
    activity_id = Keyword.get(opts, :activity_id)

    %LocalUserFollow{}
    |> LocalUserFollow.changeset(%{
      user_id: user_id,
      direction: direction,
      remote_ap_id: remote_ap_id,
      state: state,
      activity_id: activity_id
    })
    |> Repo.insert(
      on_conflict: [set: [state: state, activity_id: activity_id, updated_at: now_utc()]],
      conflict_target: [:user_id, :direction, :remote_ap_id],
      returning: true
    )
  end

  @spec accept_follow(LocalUser.t(), String.t(), String.t()) :: :ok
  def accept_follow(%LocalUser{id: user_id}, direction, remote_ap_id) do
    Repo.update_all(
      from(f in LocalUserFollow,
        where:
          f.user_id == ^user_id and
            f.direction == ^direction and
            f.remote_ap_id == ^remote_ap_id
      ),
      set: [state: "accepted", updated_at: now_utc()]
    )

    :ok
  end

  @spec remove_follow(LocalUser.t(), String.t(), String.t()) :: :ok
  def remove_follow(%LocalUser{id: user_id}, direction, remote_ap_id) do
    Repo.delete_all(
      from(f in LocalUserFollow,
        where:
          f.user_id == ^user_id and
            f.direction == ^direction and
            f.remote_ap_id == ^remote_ap_id
      )
    )

    :ok
  end

  @spec list_follows(LocalUser.t(), String.t(), keyword()) :: [LocalUserFollow.t()]
  def list_follows(%LocalUser{id: user_id}, direction, opts \\ []) do
    state = Keyword.get(opts, :state)

    query =
      from(f in LocalUserFollow,
        where: f.user_id == ^user_id and f.direction == ^direction,
        order_by: [desc: f.inserted_at, desc: f.id]
      )

    query = if state, do: from(f in query, where: f.state == ^state), else: query
    Repo.all(query)
  end

  @spec create_note(LocalUser.t(), String.t(), String.t(), keyword()) ::
          {:ok, LocalUserNote.t()} | {:error, Ecto.Changeset.t()}
  def create_note(%LocalUser{id: user_id}, ap_id, content, opts \\ []) do
    %LocalUserNote{}
    |> LocalUserNote.changeset(%{
      user_id: user_id,
      ap_id: ap_id,
      content: String.trim(content),
      in_reply_to: Keyword.get(opts, :in_reply_to),
      published_at: Keyword.get(opts, :published_at, now_utc())
    })
    |> Repo.insert()
  end

  @spec list_notes(LocalUser.t(), keyword()) :: [LocalUserNote.t()]
  def list_notes(%LocalUser{id: user_id}, opts \\ []) do
    limit = Keyword.get(opts, :limit, 20)

    Repo.all(
      from(n in LocalUserNote,
        where: n.user_id == ^user_id,
        order_by: [desc: n.published_at, desc: n.id],
        limit: ^limit
      )
    )
  end

  @spec get_note_by_ap_id(String.t()) :: LocalUserNote.t() | nil
  def get_note_by_ap_id(ap_id) when is_binary(ap_id) do
    Repo.get_by(LocalUserNote, ap_id: ap_id)
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  defp consume_invite_in_tx(code) do
    now = now_utc()

    query =
      from(i in InviteCode,
        where:
          i.code == ^code and
            is_nil(i.revoked_at) and
            i.uses_count < i.max_uses and
            (is_nil(i.expires_at) or i.expires_at > ^now),
        lock: "FOR UPDATE"
      )

    case Repo.one(query) do
      nil ->
        {:error, :invalid_invite_code}

      invite ->
        invite
        |> InviteCode.changeset(%{uses_count: invite.uses_count + 1})
        |> Repo.update()
    end
  end

  defp generate_invite_code do
    raw = Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)
    "amic-" <> raw
  end

  defp now_utc, do: DateTime.truncate(DateTime.utc_now(), :second)

  defp normalize_blank(nil), do: nil

  defp normalize_blank(val) when is_binary(val) do
    case String.trim(val) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_blank(_), do: nil

  defp map_get(map, key) when is_atom(key) do
    Map.get(map, key) || Map.get(map, Atom.to_string(key))
  end

  defp map_get_default(map, key, default) do
    case Map.fetch(map, key) do
      {:ok, v} ->
        v

      :error ->
        case Map.fetch(map, Atom.to_string(key)) do
          {:ok, v} -> v
          :error -> default
        end
    end
  end

  defp parse_pos_int(val, _default) when is_integer(val) and val > 0, do: val

  defp parse_pos_int(val, default) when is_binary(val) do
    case Integer.parse(val) do
      {n, ""} when n > 0 -> n
      _ -> default
    end
  end

  defp parse_pos_int(_, default), do: default
end
