defmodule AmicStore.OptOutEntry do
  @moduledoc """
  One row of the opt-out registry.

  See `AmicStore.OptOut` for why this is a separate table rather than a flag on
  `actors`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "opt_outs" do
    field(:ap_id, :string)
    field(:reason, :string)

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(entry \\ %__MODULE__{}, attrs) do
    entry
    |> cast(attrs, [:ap_id, :reason])
    |> validate_required([:ap_id])
    |> unique_constraint(:ap_id)
  end
end
