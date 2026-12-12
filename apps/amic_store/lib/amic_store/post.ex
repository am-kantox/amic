defmodule AmicStore.Post do
  @moduledoc """
  A crawled post, stored as derived features only.

  ## Privacy policy

  `content_hash` is a SHA-256 of the post body; the body itself is **not**
  stored. `topics` and `langs` are the derived features the semantic layer
  needs. This means re-embedding with a new model requires a re-crawl — the
  accepted trade for not retaining user text.

  Set `:store_post_text` in config to opt into retaining bodies.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "posts" do
    field(:actor_id, :integer)
    field(:ap_id, :string)
    field(:published_at, :utc_datetime)
    field(:langs, {:array, :string}, default: [])
    field(:topics, {:array, :string}, default: [])
    field(:content_hash, :string)

    timestamps(type: :utc_datetime)
  end

  @required [:actor_id, :ap_id, :content_hash]

  @doc false
  def changeset(post \\ %__MODULE__{}, attrs) do
    post
    |> cast(attrs, @required ++ [:published_at, :langs, :topics])
    |> validate_required(@required)
    |> unique_constraint(:ap_id)
  end

  @doc """
  SHA-256 of a post body, hex-encoded.

  Used to detect edits and duplicates without retaining the text.
  """
  @spec hash(String.t()) :: String.t()
  def hash(body) when is_binary(body) do
    :sha256 |> :crypto.hash(body) |> Base.encode16(case: :lower)
  end
end
