defmodule AmicCrawl.Worker.PruneRequestWindows do
  @moduledoc """
  Oban worker that deletes expired request windows.

  `AmicStore.RequestWindow` also prunes opportunistically on a fraction of
  claims, so the table stays bounded without a scheduler. This job exists for the
  case where that is not enough: a burst of distinct keys can grow the table
  faster than one-in-a-hundred sweeps keep up with, and an operator wants a
  guaranteed bound rather than a probabilistic one.

  Scheduled nightly by default. The work is a single indexed `DELETE`, so running
  it more often costs nothing.
  """

  use Oban.Worker, max_attempts: 3, unique: [period: 3_600]

  alias AmicStore.RequestWindow

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    removed = RequestWindow.prune()

    Logger.info("amic: pruned #{removed} expired request window(s)")
    :ok
  end

  @doc """
  Build an Oban changeset for the nightly prune.
  """
  @spec new_job(keyword()) :: Oban.Job.changeset()
  def new_job(opts \\ []) do
    opts = Keyword.take(opts, [:queue, :scheduled_at, :max_attempts, :unique])
    new(%{}, opts)
  end
end
