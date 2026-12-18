defmodule AmicStore.LocalUser do
  @moduledoc """
  A locally registered Amic user, who is also an ActivityPub `Person` actor on
  this instance (`https://<host>/users/<username>`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @statuses ~W(pending active rejected suspended)
  @roles ~W(user admin)
  @reserved_usernames ~W(
    amic admin administrator root system support help
    actor actors user users inbox outbox followers following
    health ready v1 api login logout register signup signin
    search graph suggestions bridges reciprocal optout
    about explore home public settings tags oauth nodeinfo
    well-known .well-known
  )

  schema "local_users" do
    field(:username, :string)
    field(:display_name, :string)
    field(:bio, :string)
    field(:password_hash, :string)
    field(:role, :string, default: "user")
    field(:status, :string, default: "pending")
    field(:registration_note, :string)
    field(:approved_at, :utc_datetime)
    field(:public_key_pem, :string)
    field(:encrypted_private_key, :binary)
    field(:discoverable, :boolean, default: true)
    field(:preferences, :map, default: %{})
    field(:auth_provider, :string, default: "local")
    field(:external_ap_id, :string)
    field(:external_host, :string)
    field(:external_handle, :string)
    field(:self_import_enabled, :boolean, default: false)
    field(:encrypted_oauth_token, :binary)
    field(:last_self_import_at, :utc_datetime)
    field(:last_self_import_error, :string)

    belongs_to(:invite_code, AmicStore.InviteCode)
    belongs_to(:approved_by, __MODULE__)

    has_many(:sessions, AmicStore.UserSession, foreign_key: :user_id)
    has_many(:history, AmicStore.UserHistory, foreign_key: :user_id)
    has_many(:follows, AmicStore.LocalUserFollow, foreign_key: :user_id)
    has_many(:notes, AmicStore.LocalUserNote, foreign_key: :user_id)

    timestamps(type: :utc_datetime)
  end

  def valid_statuses, do: @statuses
  def valid_roles, do: @roles
  @spec reserved_usernames() :: MapSet.t(String.t())
  def reserved_usernames, do: MapSet.new(@reserved_usernames)

  @spec reserved_username?(String.t()) :: boolean()
  def reserved_username?(username), do: username in @reserved_usernames

  def registration_changeset(user \\ %__MODULE__{}, attrs) do
    user
    |> cast(attrs, [
      :username,
      :display_name,
      :bio,
      :password_hash,
      :role,
      :status,
      :registration_note,
      :invite_code_id,
      :approved_by_id,
      :approved_at,
      :public_key_pem,
      :encrypted_private_key,
      :discoverable,
      :preferences,
      :auth_provider,
      :external_ap_id,
      :external_host,
      :external_handle
    ])
    |> update_change(:username, fn u -> u |> String.trim() |> String.downcase() end)
    |> validate_required([:username, :password_hash, :public_key_pem, :encrypted_private_key])
    |> validate_length(:username, min: 3, max: 30)
    |> validate_format(:username, ~r/^[a-z0-9][a-z0-9_]*$/,
      message:
        "must start with a letter or digit and contain only lowercase letters, digits, and underscores"
    )
    |> validate_not_reserved()
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:role, @roles)
    |> validate_inclusion(:auth_provider, ~W(local fediverse))
    |> unique_constraint(:username, name: :local_users_lower_username_index)
    |> unique_constraint(:external_ap_id, name: :local_users_external_ap_id_index)
  end

  def status_changeset(user, attrs) do
    user
    |> cast(attrs, [:status, :role, :approved_by_id, :approved_at])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:role, @roles)
  end

  def profile_changeset(user, attrs) do
    user
    |> cast(attrs, [:display_name, :bio, :discoverable, :preferences])
    |> validate_length(:display_name, max: 80)
    |> validate_length(:bio, max: 500)
  end

  def self_import_changeset(user, attrs) do
    cast(user, attrs, [
      :self_import_enabled,
      :encrypted_oauth_token,
      :last_self_import_at,
      :last_self_import_error
    ])
  end

  defp validate_not_reserved(changeset) do
    validate_change(changeset, :username, fn :username, username ->
      if username in @reserved_usernames do
        [username: "is reserved"]
      else
        []
      end
    end)
  end
end
