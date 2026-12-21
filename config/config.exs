import Config

config :amic_store, AmicStore.Repo,
  database: System.get_env("AMIC_DB_NAME", "amic_dev"),
  username: System.get_env("AMIC_DB_USER", "postgres"),
  password: System.get_env("AMIC_DB_PASS", "postgres"),
  hostname: System.get_env("AMIC_DB_HOST", "localhost"),
  port: String.to_integer(System.get_env("AMIC_DB_PORT", "5432")),
  pool_size: 10

config :amic_store, ecto_repos: [AmicStore.Repo]

parse_float = fn env_var, default ->
  raw = System.get_env(env_var, default)

  case Float.parse(raw) do
    {val, ""} -> val
    _ -> String.to_float(default)
  end
end

config :amic_crawl,
  rate_limit_per_host: parse_float.("AMIC_RATE_PER_HOST", "1.0"),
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
  queues: [default: 5, crawl_default: 5, profile_default: 5],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 7},
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
    {Oban.Plugins.Cron,
     crontab: [
       {"0 3 * * *", AmicCrawl.Worker.PruneRequestWindows},
       {"30 3 * * *", AmicApi.Worker.SyncSelfImport},
       {"* * * * *", AmicCrawl.Worker.ProfileActor, args: %{"backfill" => true}},
       {"* * * * *", AmicCrawl.Worker.CrawlActor, args: %{"backfill_first_circle" => true}}
     ]}
  ]

config :logger, level: :info

config :amic_api,
  port: String.to_integer(System.get_env("AMIC_PORT", "4000")),
  aggregator_id: System.get_env("AMIC_ACTOR_ID", "https://amic.example/actor"),
  start_server: true

# The LLM is optional; the default adapter is a no-op.
config :amic_nlp, :llm, AmicNlp.Llm.Null

import_config "#{config_env()}.exs"
