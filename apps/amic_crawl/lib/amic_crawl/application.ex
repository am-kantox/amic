defmodule AmicCrawl.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      AmicCrawl.RateLimiter
    ]

    opts = [strategy: :one_for_one, name: AmicCrawl.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
