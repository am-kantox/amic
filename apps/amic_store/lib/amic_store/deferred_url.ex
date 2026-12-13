defmodule AmicStore.DeferredUrl do
  @moduledoc """
  One URL a crawl could not fetch yet.

  A crawl defers URLs when a host is rate limited or its daily budget is spent.
  Without persisting them, that work is simply lost: the crawl reports what it
  skipped and then forgets it, so a large crawl never finishes — it just
  repeatedly reaches the same wall.

  ## Why a table rather than an in-memory queue

  The whole point is to survive the process. An Oban worker that snoozes and
  restarts must find the deferred work still waiting, otherwise "durable" is a
  description of the scheduler rather than of the crawl.

  ## Uniqueness

  `(url, seed)` is unique. The same URL can legitimately be deferred by two
  different crawl roots, and each root needs to resume its own frontier; but a
  single root deferring the same URL twice should not queue it twice.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "deferred_urls" do
    field(:url, :string)
    field(:seed, :string)
    field(:depth, :integer, default: 0)
    field(:reason, :string, default: "rate_limited")
    field(:attempts, :integer, default: 0)
    field(:next_attempt_at, :utc_datetime)

    timestamps(type: :utc_datetime)
  end

  @required [:url, :seed]

  @doc false
  def changeset(deferred \\ %__MODULE__{}, attrs) do
    deferred
    |> cast(attrs, @required ++ [:depth, :reason, :attempts, :next_attempt_at])
    |> validate_required(@required)
    |> validate_inclusion(:reason, ~w(rate_limited budget_exhausted))
    |> validate_number(:depth, greater_than_or_equal_to: 0)
    |> validate_number(:attempts, greater_than_or_equal_to: 0)
    |> unique_constraint([:url, :seed])
  end
end
