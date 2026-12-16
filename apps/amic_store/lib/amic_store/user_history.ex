defmodule AmicStore.UserHistory do
  @moduledoc """
  Per-user activity history: searches, graph lookups, bookmarks, and dismissed
  suggestions.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @kinds ~w(search graph bookmark dismiss)

  schema "user_history" do
    field(:kind, :string)
    field(:query, :string)
    field(:metadata, :map, default: %{})

    belongs_to(:user, AmicStore.LocalUser)

    timestamps(type: :utc_datetime)
  end

  def valid_kinds, do: @kinds

  def changeset(entry \\ %__MODULE__{}, attrs) do
    entry
    |> cast(attrs, [:user_id, :kind, :query, :metadata])
    |> validate_required([:user_id, :kind, :query])
    |> validate_inclusion(:kind, @kinds)
    |> validate_length(:query, min: 1, max: 500)
  end
end
