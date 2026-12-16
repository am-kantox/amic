defmodule AmicStore.Crypto do
  @moduledoc """
  Password hashing, session token hashing, and AES-256-GCM encryption for
  per-user ActivityPub private keys.

  Uses Erlang/OTP's built-in `:crypto` primitives so Amic stays free of native
  password-hashing build dependencies.
  """

  @pbkdf2_iterations 210_000
  @pbkdf2_key_len 32
  @salt_bytes 16
  @gcm_iv_bytes 12
  @gcm_tag_bytes 16
  @aad "amic:local_user:private_key:v1"

  # ---------------------------------------------------------------------------
  # Password hashing (PBKDF2-HMAC-SHA256)
  # ---------------------------------------------------------------------------

  @doc """
  Hash `password` with PBKDF2-HMAC-SHA256 and a random salt.

  Format: `pbkdf2_sha256$<iterations>$<base64_salt>$<base64_dk>`.
  """
  @spec hash_password(String.t(), keyword()) :: String.t()
  def hash_password(password, opts \\ []) when is_binary(password) do
    iterations = Keyword.get(opts, :iterations, default_iterations())
    salt = :crypto.strong_rand_bytes(@salt_bytes)
    dk = :crypto.pbkdf2_hmac(:sha256, password, salt, iterations, @pbkdf2_key_len)

    "pbkdf2_sha256$#{iterations}$#{Base.encode64(salt)}$#{Base.encode64(dk)}"
  end

  @doc """
  Verify `password` against a stored `hash` in constant time.
  """
  @spec verify_password(String.t(), String.t()) :: boolean()
  def verify_password(password, stored_hash)
      when is_binary(password) and is_binary(stored_hash) do
    with ["pbkdf2_sha256", iter_str, salt_b64, dk_b64] <- String.split(stored_hash, "$"),
         {iterations, ""} when iterations > 0 <- Integer.parse(iter_str),
         {:ok, salt} <- Base.decode64(salt_b64),
         {:ok, expected_dk} <- Base.decode64(dk_b64) do
      actual_dk = :crypto.pbkdf2_hmac(:sha256, password, salt, iterations, byte_size(expected_dk))
      secure_compare(actual_dk, expected_dk)
    else
      _ -> false
    end
  end

  def verify_password(_, _), do: false

  # ---------------------------------------------------------------------------
  # Token hashing & generation
  # ---------------------------------------------------------------------------

  @doc "Generate a URL-safe random token."
  @spec random_token(pos_integer()) :: String.t()
  def random_token(bytes \\ 32) do
    :crypto.strong_rand_bytes(bytes) |> Base.url_encode64(padding: false)
  end

  @doc "SHA-256 digest of a bearer/session token for storage."
  @spec hash_token(String.t()) :: binary()
  def hash_token(token) when is_binary(token) do
    :crypto.hash(:sha256, token)
  end

  # ---------------------------------------------------------------------------
  # Private key encryption at rest (AES-256-GCM)
  # ---------------------------------------------------------------------------

  @doc """
  Encrypt `plaintext` (e.g. a PEM-encoded RSA private key) using AES-256-GCM.

  Wire format: `<<1, iv::binary-12, tag::binary-16, ciphertext::binary>>`.
  """
  @spec encrypt_key(binary()) :: binary()
  def encrypt_key(plaintext) when is_binary(plaintext) do
    iv = :crypto.strong_rand_bytes(@gcm_iv_bytes)
    key = encryption_key()

    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, plaintext, @aad, @gcm_tag_bytes, true)

    <<1, iv::binary-size(@gcm_iv_bytes), tag::binary-size(@gcm_tag_bytes), ciphertext::binary>>
  end

  @doc """
  Decrypt a blob produced by `encrypt_key/1`.
  """
  @spec decrypt_key(binary()) :: {:ok, binary()} | {:error, :decryption_failed}
  def decrypt_key(
        <<1, iv::binary-size(@gcm_iv_bytes), tag::binary-size(@gcm_tag_bytes),
          ciphertext::binary>>
      ) do
    key = encryption_key()

    case :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, ciphertext, @aad, tag, false) do
      plaintext when is_binary(plaintext) -> {:ok, plaintext}
      :error -> {:error, :decryption_failed}
    end
  end

  def decrypt_key(_), do: {:error, :decryption_failed}

  @doc "Generate a 2048-bit RSA keypair as `{private_pem, public_pem}`."
  @spec generate_rsa_keypair() :: {String.t(), String.t()}
  def generate_rsa_keypair do
    private_key = :public_key.generate_key({:rsa, 2048, 65_537})
    {:RSAPrivateKey, _version, modulus, public_exponent, _, _, _, _, _, _, _} = private_key

    private_pem =
      :public_key.pem_encode([:public_key.pem_entry_encode(:RSAPrivateKey, private_key)])

    public_pem =
      :public_key.pem_encode([
        :public_key.pem_entry_encode(
          :SubjectPublicKeyInfo,
          {:RSAPublicKey, modulus, public_exponent}
        )
      ])

    {private_pem, public_pem}
  end

  @doc "Constant-time binary comparison."
  @spec secure_compare(binary(), binary()) :: boolean()
  def secure_compare(a, b) when is_binary(a) and is_binary(b) do
    byte_size(a) == byte_size(b) and :crypto.hash_equals(a, b)
  end

  def secure_compare(_, _), do: false

  defp encryption_key do
    secret =
      Application.get_env(:amic_store, :secret_key_base) ||
        "amic-dev-secret-key-base-do-not-use-in-prod"

    :crypto.hash(:sha256, "amic:key-encryption:" <> secret)
  end

  defp default_iterations do
    Application.get_env(:amic_store, :pbkdf2_iterations, @pbkdf2_iterations)
  end
end
