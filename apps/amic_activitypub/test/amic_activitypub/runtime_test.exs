defmodule AmicActivitypub.RuntimeTest do
  use ExUnit.Case, async: false

  alias AmicActivitypub.Signature

  @runtime Path.expand("../../../../config/runtime.exs", __DIR__)
  @variables ~W(AMIC_DB_NAME AMIC_DB_USER AMIC_DB_PASS AMIC_DB_HOST AMIC_DB_PORT
                AMIC_ACTOR_ID AMIC_PRIVATE_KEY_PATH AMIC_PORT AMIC_DB_POOL_SIZE)

  setup do
    old = Map.new(@variables, &{&1, System.get_env(&1)})
    Enum.each(@variables, &System.delete_env/1)
    directory = Path.join(System.tmp_dir!(), "amic-runtime-#{System.unique_integer([:positive])}")
    File.mkdir!(directory)
    File.chmod!(directory, 0o700)
    {private, public} = Signature.generate_keypair()
    path = Path.join(directory, "actor.pem")
    File.write!(path, private)
    File.chmod!(path, 0o600)

    System.put_env(%{
      "AMIC_DB_NAME" => "amic_prod",
      "AMIC_DB_USER" => "amic",
      "AMIC_DB_PASS" => "test-only",
      "AMIC_ACTOR_ID" => "https://amic.oeditus.com/actor",
      "AMIC_PRIVATE_KEY_PATH" => path
    })

    on_exit(fn ->
      Enum.each(old, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)

      File.rm_rf!(directory)
    end)

    %{public: public, path: path}
  end

  test "production advertises the public half of its persistent signing key", context do
    config = Config.Reader.read!(@runtime, env: :prod)
    api = Keyword.fetch!(config, :amic_api)
    signing = config |> Keyword.fetch!(:amic_activitypub) |> Keyword.fetch!(:signing)
    assert Keyword.get(api, :public_key_pem) == context.public
    assert Keyword.get(api, :key_id) == Keyword.get(signing, :key_id)
    assert Keyword.get(signing, :private_key_path) == context.path
    assert Keyword.get(api, :aggregator_id) <> "#main-key" == Keyword.get(signing, :key_id)
    assert Keyword.get(api, :ip) == {127, 0, 0, 1}
  end

  test "production requires credentials and a signing-key path" do
    for name <- ~W(AMIC_DB_NAME AMIC_DB_USER AMIC_DB_PASS AMIC_ACTOR_ID AMIC_PRIVATE_KEY_PATH) do
      value = System.fetch_env!(name)
      System.delete_env(name)

      assert_raise RuntimeError, "#{name} must be configured in production", fn ->
        Config.Reader.read!(@runtime, env: :prod)
      end

      System.put_env(name, value)
    end
  end

  test "invalid or unreadable keys yield a sanitized error", %{path: path} do
    File.write!(path, "not a key")

    assert_raise RuntimeError, ~r/readable, unencrypted RSA key/, fn ->
      Config.Reader.read!(@runtime, env: :prod)
    end

    File.rm!(path)

    assert_raise RuntimeError, ~r/readable, unencrypted RSA key/, fn ->
      Config.Reader.read!(@runtime, env: :prod)
    end
  end

  test "production rejects placeholder, non-HTTPS and non-actor identities" do
    for id <- [
          "https://amic.example/actor",
          "http://amic.oeditus.com/actor",
          "https://amic.oeditus.com/elsewhere",
          "https://amic.oeditus.com/actor#key"
        ] do
      System.put_env("AMIC_ACTOR_ID", id)

      assert_raise RuntimeError, ~r/public HTTPS URL/, fn ->
        Config.Reader.read!(@runtime, env: :prod)
      end
    end
  end

  test "test configuration does not depend on deployment secrets" do
    Enum.each(@variables, &System.delete_env/1)
    assert Config.Reader.read!(@runtime, env: :test) == []
  end
end
