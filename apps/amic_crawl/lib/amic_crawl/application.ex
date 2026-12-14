defmodule AmicCrawl.Application do
  @moduledoc """
  Supervision tree for the crawl layer.

  Children:

    * `AmicCrawl.RateLimiter` — per-host token buckets
    * `AmicCrawl.RobotsCache` — cached `robots.txt` bodies per host
    * `Oban` — durable, retryable crawl jobs

  Oban is started in every environment except `:test`, where jobs are executed
  manually (`Oban.Testing.perform_job/2`) so tests do not depend on a running
  scheduler.
  """

  use Application

  @impl true
  def start(_type, _args) do
    limiter_opts = [
      rate: Application.get_env(:amic_crawl, :rate_limit_per_host, 1.0),
      burst: Application.get_env(:amic_crawl, :burst_per_host, 3)
    ]

    children =
      [{AmicCrawl.RateLimiter, limiter_opts}, AmicCrawl.RobotsCache] ++ oban_children()

    opts = [strategy: :one_for_one, name: AmicCrawl.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp oban_children do
    if Application.get_env(:amic_crawl, :start_oban, true) do
      [{Oban, Application.fetch_env!(:amic_crawl, Oban)}]
    else
      []
    end
  end
end
