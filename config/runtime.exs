import Config

parse_int = fn env_var, default ->
  case System.get_env(env_var) do
    nil ->
      default

    raw ->
      case Integer.parse(raw) do
        {val, ""} -> val
        _ -> default
      end
  end
end

parse_float = fn env_var, default ->
  case System.get_env(env_var) do
    nil ->
      default

    raw ->
      case Float.parse(raw) do
        {val, ""} -> val
        _ -> default
      end
  end
end

if config_env() != :test do
  config :amic_store, AmicStore.Repo,
    database: System.get_env("AMIC_DB_NAME", "amic_dev"),
    username: System.get_env("AMIC_DB_USER", "postgres"),
    password: System.get_env("AMIC_DB_PASS", "postgres"),
    hostname: System.get_env("AMIC_DB_HOST", "localhost"),
    port: parse_int.("AMIC_DB_PORT", 5432)

  config :amic_crawl,
    rate_limit_per_host: parse_float.("AMIC_RATE_PER_HOST", 1.0),
    burst_per_host: parse_int.("AMIC_BURST_PER_HOST", 3),
    max_depth: parse_int.("AMIC_MAX_DEPTH", 2),
    max_actors: parse_int.("AMIC_MAX_ACTORS", 500),
    robots_ttl_seconds: parse_int.("AMIC_ROBOTS_TTL", 3600),
    robots_failure_ttl_seconds: parse_int.("AMIC_ROBOTS_FAILURE_TTL", 300),
    default_daily_limit: parse_int.("AMIC_DAILY_LIMIT", 500)

  config :amic_api,
    port: parse_int.("AMIC_PORT", 4000),
    aggregator_id: System.get_env("AMIC_ACTOR_ID", "https://amic.example/actor")
end
