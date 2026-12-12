import Config

if config_env() == :test do
  config :amic_store, AmicStore.Repo,
    database: System.get_env("AMIC_TEST_DB_NAME", "amic_test"),
    username: System.get_env("AMIC_DB_USER", "postgres"),
    password: System.get_env("AMIC_DB_PASS", "postgres"),
    hostname: System.get_env("AMIC_DB_HOST", "localhost"),
    port: String.to_integer(System.get_env("AMIC_DB_PORT", "5432")),
    pool: Ecto.Adapters.SQL.Sandbox,
    pool_size: 10
end
