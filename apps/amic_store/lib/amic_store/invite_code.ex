defmodule AmicStore.InviteCode do
  @moduledoc """
  Single- or multi-use invite code for instant registration on an Amic node.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "invite_codes" do
    field(:code, :string)
    field(:max_uses, :integer, default: 1)
    field(:uses_count, :integer, default: 0)
    field(:note, :string)
    field(:expires_at, :utc_datetime)
    field(:revoked_at, :utc_datetime)

    belongs_to(:created_by, AmicStore.LocalUser)

    timestamps(type: :utc_datetime)
  end

  def changeset(invite \\ %__MODULE__{}, attrs) do
    invite
    |> cast(attrs, [
      :code,
      :created_by_id,
      :max_uses,
      :uses_count,
      :note,
      :expires_at,
      :revoked_at
    ])
    |> validate_required([:code, :max_uses])
    |> validate_number(:max_uses, greater_than: 0, less_than_or_equal_to: 1_000)
    |> validate_number(:uses_count, greater_than_or_equal_to: 0)
    |> unique_constraint(:code)
  end

  def active?(%__MODULE__{
        revoked_at: nil,
        uses_count: used,
        max_uses: max,
        expires_at: expires_at
      }) do
    not_expired =
      is_nil(expires_at) or DateTime.compare(expires_at, DateTime.utc_now()) == :gt

    used < max and not_expired
  end

  def active?(%__MODULE__{}), do: false
end
