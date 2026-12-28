defmodule AmicApi.Application do
  @moduledoc """
  Supervision tree for the HTTP API.

  Bandit serves `AmicApi.Router`. The listener is only started when
  `:start_server` is true, so tests can exercise the router with
  `Plug.Test` without binding a port.

  `AmicApi.KeyCache` owns the ETS table holding cached remote public keys.
  """

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [AmicApi.KeyCache, AmicApi.GraphCache, AmicApi.HourlyLimit, AmicApi.Throttle] ++
        server_children()

    opts = [strategy: :one_for_one, name: AmicApi.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp server_children do
    if Application.get_env(:amic_api, :start_server, true) do
      [
        {Bandit,
         plug: AmicApi.Router,
         scheme: :http,
         ip: Application.get_env(:amic_api, :ip, {0, 0, 0, 0}),
         port: Application.get_env(:amic_api, :port, 4000)}
      ]
    else
      []
    end
  end
end
