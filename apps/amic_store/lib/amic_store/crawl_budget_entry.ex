defmodule AmicStore.CrawlBudgetEntry do
  @moduledoc """
  One host's request count for one day.

  See `AmicStore.CrawlBudget` for why budgets outlive a single crawl run.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "crawl_budgets" do
    field(:host, :string)
    field(:day, :date)
    field(:count, :integer, default: 0)

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(entry \\ %__MODULE__{}, attrs) do
    entry
    |> cast(attrs, [:host, :day, :count])
    |> validate_required([:host, :day, :count])
    |> validate_number(:count, greater_than_or_equal_to: 0)
    |> unique_constraint([:host, :day])
  end
end
