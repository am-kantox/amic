defmodule AmicStore.Repo do
  @moduledoc """
  Ecto repository for Amic's Postgres store.
  """
  use Ecto.Repo, otp_app: :amic_store, adapter: Ecto.Adapters.Postgres
end
