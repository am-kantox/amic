defmodule AmicApi.Worker.DeliverActivity do
  @moduledoc """
  Oban worker for asynchronous, retryable ActivityPub inbox deliveries.

  Delivers `Create(amic:SuggestionCollection)` and `Accept(Follow)` activities
  without blocking the inbound HTTP request.
  """

  use Oban.Worker, queue: :default, max_attempts: 5

  alias AmicApi.Delivery

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"actor_id" => actor_id, "activity" => activity}}) do
    case Delivery.deliver_activity(actor_id, activity) do
      :ok -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
