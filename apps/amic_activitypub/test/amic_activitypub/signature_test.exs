defmodule AmicActivitypub.SignatureTest do
  use ExUnit.Case, async: true

  alias AmicActivitypub.Signature

  setup_all do
    {private_pem, public_pem} = Signature.generate_keypair()
    %{private_pem: private_pem, public_pem: public_pem}
  end

  describe "generate_keypair/0" do
    test "produces a usable PEM pair" do
      {private_pem, public_pem} = Signature.generate_keypair()
      assert private_pem =~ "BEGIN RSA PRIVATE KEY"
      assert public_pem =~ "BEGIN PUBLIC KEY"
    end
  end

  describe "signing_string/3" do
    test "puts the request target first, lowercased" do
      string = Signature.signing_string("GET", "/users/alice", [{"host", "example.com"}])
      assert string == "(request-target): get /users/alice\nhost: example.com"
    end

    test "lowercases header names but preserves values" do
      string = Signature.signing_string("POST", "/inbox", [{"Host", "Example.COM"}])
      assert string =~ "host: Example.COM"
      refute string =~ "Host:"
    end
  end

  describe "header_list/1" do
    test "always includes the request target first" do
      assert Signature.header_list(["host", "date"]) == "(request-target) host date"
    end
  end

  describe "digest/1" do
    test "produces a SHA-256 digest header value" do
      assert Signature.digest("hello") ==
               "SHA-256=" <> Base.encode64(:crypto.hash(:sha256, "hello"))
    end
  end

  describe "sign/4 and verify/4 round trip" do
    test "a signature verifies against the matching public key", %{
      private_pem: priv,
      public_pem: pub
    } do
      headers = %{
        "host" => "instance.example",
        "date" => "Tue, 12 Dec 2026 06:58:00 GMT",
        "digest" => Signature.digest("")
      }

      {:ok, header} =
        Signature.sign("GET", "/users/alice", headers,
          key_id: "https://amic/#main-key",
          private_key: priv
        )

      assert header =~ "keyId=\"https://amic/#main-key\""
      assert header =~ "algorithm=\"rsa-sha256\""

      assert {:ok, "https://amic/#main-key"} =
               Signature.verify("GET", "/users/alice", Map.put(headers, "signature", header), pub)
    end

    test "verification fails when the path is tampered with", %{
      private_pem: priv,
      public_pem: pub
    } do
      headers = %{"host" => "h", "date" => "d", "digest" => "x"}

      {:ok, header} =
        Signature.sign("GET", "/users/alice", headers, key_id: "k", private_key: priv)

      assert {:error, :invalid_signature} =
               Signature.verify("GET", "/users/bob", Map.put(headers, "signature", header), pub)
    end

    test "verification fails when the method is tampered with", %{
      private_pem: priv,
      public_pem: pub
    } do
      headers = %{"host" => "h", "date" => "d", "digest" => "x"}

      {:ok, header} = Signature.sign("GET", "/inbox", headers, key_id: "k", private_key: priv)

      assert {:error, :invalid_signature} =
               Signature.verify("POST", "/inbox", Map.put(headers, "signature", header), pub)
    end

    test "verification fails against a different key", %{private_pem: priv} do
      {_, other_pub} = Signature.generate_keypair()
      headers = %{"host" => "h", "date" => "d", "digest" => "x"}

      {:ok, header} = Signature.sign("GET", "/x", headers, key_id: "k", private_key: priv)

      assert {:error, :invalid_signature} =
               Signature.verify("GET", "/x", Map.put(headers, "signature", header), other_pub)
    end

    test "signing fails when a required header is missing", %{private_pem: priv} do
      assert {:error, {:missing_header, "digest"}} =
               Signature.sign("GET", "/x", %{"host" => "h", "date" => "d"},
                 key_id: "k",
                 private_key: priv
               )
    end
  end

  describe "parse_signature_header/1" do
    test "returns an error for nil" do
      assert {:error, :missing_signature} = Signature.parse_signature_header(nil)
    end

    test "parses a well-formed header" do
      header =
        ~s|keyId="https://a/#k",algorithm="rsa-sha256",headers="(request-target) host date",signature="| <>
          Base.encode64("sig") <> ~s|"|

      assert {:ok, parsed} = Signature.parse_signature_header(header)
      assert parsed.key_id == "https://a/#k"
      assert parsed.algorithm == "rsa-sha256"
      assert parsed.headers == ["(request-target)", "host", "date"]
      assert parsed.signature == "sig"
    end

    test "handles quoted values containing commas" do
      header =
        ~s|keyId="https://a/#k",headers="(request-target) host,date",signature="| <>
          Base.encode64("s") <> ~s|"|

      assert {:ok, parsed} = Signature.parse_signature_header(header)
      assert parsed.headers == ["(request-target)", "host,date"]
    end

    test "returns an error for a malformed header" do
      assert {:error, {:malformed_signature_header, _}} =
               Signature.parse_signature_header("garbage")
    end

    test "returns an error when the signature param is absent" do
      assert {:error, {:missing_param, "signature"}} =
               Signature.parse_signature_header(~s|keyId="k"|)
    end
  end
end
