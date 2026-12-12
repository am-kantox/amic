defmodule AmicStore.ActorTopic do
  @moduledoc """
  One topic weight for an actor — a row of the semantic layer.

  Sparse by design: an actor has a handful of topic rows, not a dense vector.
  See the migration for why this beats a pgvector column at Amic's scale.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "actor_topics" do
    field(:actor_id, :integer)
    field(:topic, :string)
    field(:weight, :float, default: 0.0)

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(actor_topic \\ %__MODULE__{}, attrs) do
    actor_topic
    |> cast(attrs, [:actor_id, :topic, :weight])
    |> validate_required([:actor_id, :topic, :weight])
    |> validate_number(:weight, greater_than_or_equal_to: 0.0)
    |> unique_constraint([:actor_id, :topic])
  end
end
