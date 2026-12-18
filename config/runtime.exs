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
  required = fn name ->
    case System.get_env(name) do
      value when is_binary(value) and value != "" -> value
      _ -> raise "#{name} must be configured in production"
    end
  end

  production = config_env() == :prod

  config :amic_store, AmicStore.Repo,
    database:
      if(production,
        do: required.("AMIC_DB_NAME"),
        else: System.get_env("AMIC_DB_NAME", "amic_dev")
      ),
    username:
      if(production,
        do: required.("AMIC_DB_USER"),
        else: System.get_env("AMIC_DB_USER", "postgres")
      ),
    password:
      if(production,
        do: required.("AMIC_DB_PASS"),
        else: System.get_env("AMIC_DB_PASS", "postgres")
      ),
    hostname: System.get_env("AMIC_DB_HOST", "localhost"),
    port: parse_int.("AMIC_DB_PORT", 5432),
    pool_size: parse_int.("AMIC_DB_POOL_SIZE", 5)

  config :amic_crawl,
    rate_limit_per_host: parse_float.("AMIC_RATE_PER_HOST", 1.0),
    burst_per_host: parse_int.("AMIC_BURST_PER_HOST", 3),
    max_depth: parse_int.("AMIC_MAX_DEPTH", 2),
    max_actors: parse_int.("AMIC_MAX_ACTORS", 500),
    robots_ttl_seconds: parse_int.("AMIC_ROBOTS_TTL", 3600),
    robots_failure_ttl_seconds: parse_int.("AMIC_ROBOTS_FAILURE_TTL", 300),
    default_daily_limit: parse_int.("AMIC_DAILY_LIMIT", 500)

  actor_id =
    if production,
      do: required.("AMIC_ACTOR_ID"),
      else: System.get_env("AMIC_ACTOR_ID", "https://amic.example/actor")

  if production do
    case URI.parse(actor_id) do
      %URI{scheme: "https", host: host, path: "/actor", query: nil, fragment: nil, userinfo: nil}
      when is_binary(host) and host != "" and host != "amic.example" ->
        :ok

      _ ->
        raise "AMIC_ACTOR_ID must be a public HTTPS URL ending in /actor"
    end
  end

  config :amic_api,
    ip: if(production, do: {127, 0, 0, 1}, else: {0, 0, 0, 0}),
    port: parse_int.("AMIC_PORT", 4000),
    aggregator_id: actor_id

  key_path =
    if production,
      do: required.("AMIC_PRIVATE_KEY_PATH"),
      else: System.get_env("AMIC_PRIVATE_KEY_PATH")

  if key_path do
    # Validate once at boot, derive the advertised key from the signing key,
    # and never include PEM data in an exception or log message.
    public_pem =
      try do
        [entry] = key_path |> File.read!() |> :public_key.pem_decode()

        {:RSAPrivateKey, _, modulus, exponent, _, _, _, _, _, _, _} =
          :public_key.pem_entry_decode(entry)

        true = bit_size(:binary.encode_unsigned(modulus)) >= 2048

        :public_key.pem_encode([
          :public_key.pem_entry_encode(:SubjectPublicKeyInfo, {:RSAPublicKey, modulus, exponent})
        ])
      rescue
        _ ->
          raise "AMIC_PRIVATE_KEY_PATH must reference a readable, unencrypted RSA key (2048+ bits)"
      end

    config :amic_activitypub, :signing,
      private_key_path: key_path,
      key_id: actor_id <> "#main-key"

    config :amic_api,
      private_key_path: key_path,
      public_key_pem: public_pem,
      key_id: actor_id <> "#main-key"

    secret_key_base =
      case System.get_env("AMIC_SECRET_KEY_BASE") do
        val when is_binary(val) and byte_size(val) >= 32 ->
          val

        _ ->
          # Derive a stable encryption secret from the host's persistent signing
          # key when AMIC_SECRET_KEY_BASE is not explicitly set.
          :crypto.hash(:sha256, "amic:secret-key-base:" <> File.read!(key_path))
          |> Base.encode64()
      end

    config :amic_store, secret_key_base: secret_key_base
  else
    if val = System.get_env("AMIC_SECRET_KEY_BASE") do
      config :amic_store, secret_key_base: val
    end
  end

  admin_handles =
    System.get_env("AMIC_ADMIN_HANDLES", "@mudasobwa@mastodon.social")
    |> String.split(",", trim: true)
    |> Enum.map(&(&1 |> String.trim() |> String.trim_leading("@") |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()

  config :amic_store, admin_handles: admin_handles

  config :amic_crawl,
    summary_ttl_days: parse_int.("AMIC_SUMMARY_TTL_DAYS", 7)

  llm_api_key =
    System.get_env("DEEPSEEK_API_KEY") ||
      System.get_env("AMIC_LLM_API_KEY")

  if is_binary(llm_api_key) and String.trim(llm_api_key) != "" do
    config :amic_nlp, :llm, AmicNlp.Llm.OpenAi

    config :amic_nlp, AmicNlp.Llm.OpenAi,
      base_url: System.get_env("AMIC_LLM_BASE_URL", "https://api.deepseek.com/v1"),
      api_key: String.trim(llm_api_key),
      model: System.get_env("AMIC_LLM_MODEL", "deepseek-chat"),
      timeout: parse_int.("AMIC_LLM_TIMEOUT", 30_000)
  end
end
