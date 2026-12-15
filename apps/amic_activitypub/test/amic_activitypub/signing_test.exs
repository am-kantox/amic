defmodule AmicActivitypub.SigningTest do
  use ExUnit.Case, async: false

  alias AmicActivitypub.{Client, Signature, Signing}

  setup do
    old = Application.fetch_env(:amic_activitypub, :signing)
    {private, public} = Signature.generate_keypair()
    directory = Path.join(System.tmp_dir!(), "amic-signing-#{System.unique_integer([:positive])}")
    File.mkdir!(directory)
    File.chmod!(directory, 0o700)
    path = Path.join(directory, "actor.pem")
    File.write!(path, private)
    File.chmod!(path, 0o600)
    key_id = "https://amic.example/actor#main-key"
    Application.put_env(:amic_activitypub, :signing, private_key_path: path, key_id: key_id)

    on_exit(fn ->
      case old do
        {:ok, value} -> Application.put_env(:amic_activitypub, :signing, value)
        :error -> Application.delete_env(:amic_activitypub, :signing)
      end

      File.rm_rf!(directory)
    end)

    %{path: path, private: private, public: public, key_id: key_id}
  end

  test "default GET signing covers query strings and nonstandard ports", context do
    fake = fn _url, headers, _opts ->
      assert headers["host"] == "remote.example:8443"

      assert {:ok, context.key_id} ==
               Signature.verify("GET", "/users/alice?page=2", headers, context.public)

      {:ok, %{"id" => "https://remote.example:8443/users/alice"}}
    end

    assert {:ok, _} =
             Client.fetch_actor("https://remote.example:8443/users/alice?page=2",
               http_client: fake
             )
  end

  test "an explicit key pair overrides deployment defaults" do
    {private, public} = Signature.generate_keypair()
    key_id = "https://another.example/actor#key"

    fake = fn _url, headers, _opts ->
      assert {:ok, ^key_id} = Signature.verify("GET", "/actor", headers, public)
      {:ok, %{}}
    end

    assert {:ok, _} =
             Client.get_json("https://remote.example/actor",
               private_key: private,
               key_id: key_id,
               http_client: fake
             )
  end

  test "explicit unsigned requests do not read the configured key", %{path: path} do
    File.rm!(path)
    assert Signing.merge(private_key: nil) == [private_key: nil]

    assert {:ok, %{}} =
             Client.get_json("https://remote.example/actor",
               private_key: nil,
               http_client: fn _, headers, _ ->
                 refute Map.has_key?(headers, "signature")
                 {:ok, %{}}
               end
             )
  end

  test "a lost signing key fails rather than silently sending unsigned requests", %{path: path} do
    File.rm!(path)
    assert_raise File.Error, fn -> Signing.options() end
  end
end
