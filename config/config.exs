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
  max_actors: String.to_integer(System.get_env("AMIC_MAX_ACTORS", "500"))

config :logger, level: :info
