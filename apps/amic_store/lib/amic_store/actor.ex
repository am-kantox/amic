defmodule AmicStore.Actor do
  @moduledoc """
  Persisted actor.

  Mirrors `AmicCore.Graph.Actor` but adds storage concerns: the ActivityPub id,
  the host (for rate limiting and per-instance caps), and timestamps.

  `content_hash` policy: Amic stores derived features, not post bodies. The
  `opted_out` column is checked at ingest **and** at query time.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "actors" do
    field(:ap_id, :string)
    field(:host, :string)
    field(:preferred_username, :string)
    field(:display_name, :string)
    field(:langs, {:array, :string}, default: [])
    field(:discoverable, :boolean, default: true)
    field(:opted_out, :boolean, default: false)
    field(:active, :boolean, default: true)
    field(:indexed_at, :utc_datetime)
    field(:follows_crawled_at, :utc_datetime)
    field(:follows_attempted_at, :utc_datetime)
    field(:profile_attempted_at, :utc_datetime)
    field(:crawl_circle, :integer)
    field(:content_summary, :string)
    field(:summary_updated_at, :utc_datetime)
    field(:summary_langs, :map)

    has_many(:outgoing_follows, AmicStore.Follow, foreign_key: :follower_id)
    has_many(:incoming_follows, AmicStore.Follow, foreign_key: :followee_id)

    timestamps(type: :utc_datetime)
  end

  @required [:ap_id, :host]
  @optional [
    :preferred_username,
    :display_name,
    :langs,
    :discoverable,
    :opted_out,
    :active,
    :indexed_at,
    :follows_crawled_at,
    :follows_attempted_at,
    :profile_attempted_at,
    :crawl_circle,
    :content_summary,
    :summary_updated_at,
    :summary_langs
  ]

  @doc "Changeset for inserting or updating an actor."
  def changeset(actor \\ %__MODULE__{}, attrs) do
    actor
    |> cast(attrs, @required ++ @optional)
    |> validate_required(@required)
    |> unique_constraint(:ap_id)
  end
end
