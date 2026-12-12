import Config

config :amic_store, AmicStore.Repo,
  database: System.get_env("AMIC_DB_NAME", "amic_dev"),
  username: System.get_env("AMIC_DB_USER", "postgres"),
  password: System.get_env("AMIC_DB_PASS", "postgres"),
  hostname: System.get_env("AMIC_DB_HOST", "localhost"),
  port: String.to_integer(System.get_env("AMIC_DB_PORT", "5432")),
  pool_size: 10

config :amic_store, ecto_repos: [AmicStore.Repo]

config :amic_crawl,
  rate_limit_per_host: String.to_float(System.get_env("AMIC_RATE_PER_HOST", "1.0")),
  burst_per_host: String.to_integer(System.get_env("AMIC_BURST_PER_HOST", "3")),
  max_depth: String.to_integer(System.get_env("AMIC_MAX_DEPTH", "2")),
  max_actors: String.to_integer(System.get_env("AMIC_MAX_ACTORS", "500")),
  start_oban: true,
  # Politeness. robots.txt is honoured even though ActivityPub does not
  # formally require it: an operator who wrote "do not crawl me" meant it.
  robots_ttl_seconds: String.to_integer(System.get_env("AMIC_ROBOTS_TTL", "3600")),
  robots_failure_ttl_seconds: String.to_integer(System.get_env("AMIC_ROBOTS_FAILURE_TTL", "300")),
  # Per-host daily request budgets, so a scheduled crawl cannot reset its
  # allowance every run.
  default_daily_limit: String.to_integer(System.get_env("AMIC_DAILY_LIMIT", "500")),
  host_daily_limits: %{}

config :amic_crawl, Oban,
  repo: AmicStore.Repo,
  queues: [crawl_default: 5],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 7},
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)}
  ]

config :logger, level: :info

config :amic_api,
  port: String.to_integer(System.get_env("AMIC_PORT", "4000")),
  aggregator_id: System.get_env("AMIC_ACTOR_ID", "https://amic.example/actor"),
  start_server: true

# The LLM is optional; the default adapter is a no-op.
config :amic_nlp, :llm, AmicNlp.Llm.Null

import_config "#{config_env()}.exs"
