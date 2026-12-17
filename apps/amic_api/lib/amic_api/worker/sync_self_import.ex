defmodule AmicApi.Worker.SyncSelfImport do
  @moduledoc """
  Daily Oban worker that refreshes follows and the latest 100 public toots for
  federated users with live self-import enabled.

  Runs in two modes:

    * **Fan-out (daily cron, empty args):** finds all active users due for sync
      (`AmicStore.Accounts.list_due_self_import_users/0`) and enqueues one job
      per user so a slow instance never blocks others.
    * **Per-user (`%{"user_id" => id}`):** runs `AmicApi.FediverseOAuth.sync_user/1`.
      Revoked tokens cleanly disable live sync and complete without retrying.
  """

  use Oban.Worker, queue: :default, max_attempts: 3, unique: [period: 3_600, fields: [:args]]

  alias AmicApi.FediverseOAuth
  alias AmicStore.Accounts

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => user_id}}) when is_integer(user_id) do
    case Accounts.get_user(user_id) do
      nil ->
        :ok

      user ->
        case FediverseOAuth.sync_user(user) do
          {:ok, _updated} ->
            Logger.info(
              "amic: synced live self-import for #{user.external_handle || user.username}"
            )

            :ok

          {:error, reason}
          when reason in [:token_revoked, :no_token, :self_import_disabled, :not_federated_user] ->
            Logger.info("amic: skipped live self-import for user #{user_id}: #{inspect(reason)}")
            :ok

          {:error, reason} ->
            Logger.warning(
              "amic: live self-import failed for user #{user_id}: #{inspect(reason)}"
            )

            {:error, reason}
        end
    end
  end

  def perform(%Oban.Job{args: %{}}) do
    users = Accounts.list_due_self_import_users()

    Enum.each(users, fn user ->
      new(%{"user_id" => user.id}) |> Oban.insert()
    end)

    Logger.info("amic: queued daily live self-import for #{length(users)} user(s)")
    :ok
  end
end
