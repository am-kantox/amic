defmodule AmicStore.UserHistory do
  @moduledoc """
  Per-user activity history: searches, graph lookups, bookmarks, dismissed
  suggestions, and approved suggestions.

  `approve` is the odd one out: it is not a log of what the user did but a
  curated list they maintain — the suggestions they have accepted, kept so the
  list can be exported and loaded on another server. It lives here because the
  storage shape is identical (one row per actor, per user) and a second table
  would buy nothing.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @kinds ~W(search graph bookmark dismiss approve)

  # A note is a person's own reminder about why they approved a suggestion —
  # "writes about compilers", "met at FOSDEM". Long enough to be useful, short
  # enough that the export stays readable.
  @max_note_length 2_000

  schema "user_history" do
    field(:kind, :string)
    field(:query, :string)
    field(:metadata, :map, default: %{})

    belongs_to(:user, AmicStore.LocalUser)

    timestamps(type: :utc_datetime)
  end

  def valid_kinds, do: @kinds

  def max_note_length, do: @max_note_length

  def changeset(entry \\ %__MODULE__{}, attrs) do
    entry
    |> cast(attrs, [:user_id, :kind, :query, :metadata])
    |> validate_required([:user_id, :kind, :query])
    |> validate_inclusion(:kind, @kinds)
    |> validate_length(:query, min: 1, max: 500)
    |> validate_note()
  end

  # The note lives inside `metadata`, which is a free-form map, so the length
  # limit has to be applied by hand rather than by `validate_length/3`.
  defp validate_note(changeset) do
    case get_change(changeset, :metadata) do
      %{"note" => note} when is_binary(note) ->
        if String.length(note) > @max_note_length do
          add_error(changeset, :metadata, "note is too long (max #{@max_note_length} characters)")
        else
          changeset
        end

      _ ->
        changeset
    end
  end
end
