import Config

config :amic_store, AmicStore.Repo,
  database: System.get_env("AMIC_TEST_DB_NAME", "amic_test"),
  username: System.get_env("AMIC_DB_USER", "postgres"),
  password: System.get_env("AMIC_DB_PASS", "postgres"),
  hostname: System.get_env("AMIC_DB_HOST", "localhost"),
  port: String.to_integer(System.get_env("AMIC_DB_PORT", "5432")),
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 10

# Oban runs in `testing: :manual` so jobs are executed explicitly with
# Oban.Testing rather than by a scheduler.
config :amic_crawl, start_oban: true, crawl_outbox: false

config :amic_crawl, Oban,
  repo: AmicStore.Repo,
  queues: false,
  plugins: false,
  testing: :manual

config :amic_store,
  pbkdf2_iterations: 1_000,
  secret_key_base: "amic-test-secret-key-base-only-for-exunit"

# Tests exercise the router with Plug.Test; binding a port would make the suite
# depend on a free port and slow it down.
config :amic_api, start_server: false, auto_crawl_on_miss: false
