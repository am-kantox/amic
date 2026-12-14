defmodule AmicStore.RequestWindowEntry do
  @moduledoc """
  One shared request window.

  See `AmicStore.RequestWindow` for why this is a table rather than ETS.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "request_windows" do
    field(:key, :string)
    field(:expires_at, :utc_datetime)

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(entry \\ %__MODULE__{}, attrs) do
    entry
    |> cast(attrs, [:key, :expires_at])
    |> validate_required([:key, :expires_at])
    |> unique_constraint(:key)
  end
end
