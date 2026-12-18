defmodule AmicActivitypub.Signature do
  @moduledoc """
  HTTP Signatures (draft-cavage) for ActivityPub request signing and
  verification.

  This is the riskiest component in Amic: instances return `403` for unsigned
  requests, and the signing string construction is easy to get subtly wrong.

  ## What we sign

  ActivityPub `GET` requests are signed with the `(request-target)`, `host`,
  `date`, and `digest` pseudo-headers:

      (request-target): get /users/alice
      host: instance.example
      date: Tue, 12 Dec 2026 06:58:00 GMT
      digest: SHA-256=...

  The `Digest` header is required for `POST`; for `GET` it is optional but
  harmless, and including it consistently avoids per-method branching.

  ## Algorithm

  RSA-SHA256. Keys are generated once per Amic deployment and published in the
  Amic actor document so remote instances can verify our requests.

  ## Verification

  `verify/3` is the mirror image, used for inbound requests. It is exposed so
  the same code path can be tested without a network round-trip.
  """

  @doc """
  Build the signing string from a method, path, and header map.

  Headers are emitted in the order given by `headers`; the `(request-target)`
  pseudo-header is always first, as the spec requires.
  """
  @spec signing_string(String.t(), String.t(), [{String.t(), String.t()}]) :: String.t()
  def signing_string(method, path, headers) do
    target = "(request-target): #{String.downcase(method)} #{path}"

    header_lines =
      Enum.map(headers, fn {name, value} -> "#{String.downcase(name)}: #{value}" end)

    Enum.join([target | header_lines], "\n")
  end

  @doc """
  The `headers` parameter value for a signature over `header_names`.
  """
  @spec header_list([String.t()]) :: String.t()
  def header_list(header_names) do
    Enum.map_join(["(request-target)" | header_names], " ", &String.downcase/1)
  end

  @doc """
  Sign a request.

  Returns the full `Signature` header value, e.g.

      keyId="https://amic.example/actor#main-key",algorithm="rsa-sha256",headers="(request-target) host date digest",signature="..."

  ## Options

    * `:key_id` — the key identifier URL (required)
    * `:private_key` — RSA private key in PEM (required)
  """
  @spec sign(String.t(), String.t(), map(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def sign(method, path, headers, opts) do
    key_id = Keyword.fetch!(opts, :key_id)
    private_key = Keyword.fetch!(opts, :private_key)

    header_names = ["host", "date", "digest"]

    with {:ok, pairs} <- collect(headers, header_names),
         {:ok, key} <- decode_private_key(private_key) do
      signature =
        method
        |> signing_string(path, pairs)
        |> :public_key.sign(:sha256, key)

      {:ok,
       ~s(keyId="#{key_id}",algorithm="rsa-sha256",) <>
         ~s(headers="#{header_list(header_names)}",) <>
         ~s(signature="#{Base.encode64(signature)}")}
    end
  end

  @supported_algorithms ["rsa-sha256", "hs2019"]

  @doc """
  Verify an inbound `Signature` header.

  Returns `{:ok, key_id}` on success so the caller can fetch the actor and check
  authorisation, or `{:error, reason}`.
  """
  @spec verify(String.t(), String.t(), map(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def verify(method, path, headers, public_key_pem) do
    with {:ok, sig} <- parse_signature_header(Map.get(headers, "signature")),
         :ok <- validate_algorithm(sig.algorithm),
         {:ok, key} <- decode_public_key(public_key_pem),
         {:ok, string} <- build_verification_string(method, path, headers, sig.headers) do
      case :public_key.verify(string, :sha256, sig.signature, key) do
        true -> {:ok, sig.key_id}
        false -> {:error, :invalid_signature}
      end
    end
  end

  defp validate_algorithm(nil), do: :ok
  defp validate_algorithm(alg) when alg in @supported_algorithms, do: :ok

  defp validate_algorithm(alg) when is_binary(alg) do
    if String.downcase(alg) in @supported_algorithms do
      :ok
    else
      {:error, {:unsupported_algorithm, alg}}
    end
  end

  defp validate_algorithm(other), do: {:error, {:unsupported_algorithm, other}}

  # Construct the signing string in the exact order listed in `sig.headers`,
  # preserving `(request-target)` at whatever position the sender signed it.
  defp build_verification_string(method, path, headers, names) do
    names
    |> Enum.reduce_while({:ok, []}, fn name, {:ok, acc} ->
      case name do
        "(request-target)" ->
          {:cont, {:ok, ["(request-target): #{String.downcase(method)} #{path}" | acc]}}

        header_name ->
          case Map.fetch(headers, header_name) do
            {:ok, value} -> {:cont, {:ok, ["#{header_name}: #{value}" | acc]}}
            :error -> {:halt, {:error, {:missing_header, header_name}}}
          end
      end
    end)
    |> case do
      {:ok, lines} -> {:ok, lines |> Enum.reverse() |> Enum.join("\n")}
      error -> error
    end
  end

  @doc """
  Parse a `Signature` header into its components.

  Returns `{:ok, %{key_id, algorithm, headers, signature}}` where `signature` is
  already base64-decoded.
  """
  @spec parse_signature_header(String.t() | nil) :: {:ok, map()} | {:error, term()}
  def parse_signature_header(nil), do: {:error, :missing_signature}

  def parse_signature_header(header) when is_binary(header) do
    with {:ok, attrs} <- scan_params(header),
         {:ok, raw} <- fetch_attr(attrs, "signature"),
         {:ok, decoded} <- Base.decode64(raw) do
      {:ok,
       %{
         key_id: Map.get(attrs, "keyid"),
         algorithm: Map.get(attrs, "algorithm"),
         headers: split_header_list(Map.get(attrs, "headers", "date")),
         signature: decoded
       }}
    end
  end

  defp fetch_attr(attrs, name) do
    case Map.fetch(attrs, name) do
      {:ok, value} -> {:ok, value}
      :error -> {:error, {:missing_param, name}}
    end
  end

  defp split_header_list(nil), do: ["date"]

  defp split_header_list(list) do
    list
    |> String.split(" ", trim: true)
    |> Enum.map(&String.downcase/1)
  end

  # Minimal RFC 7230-ish parameter scanner. Handles quoted values containing
  # commas, which naive String.split on "," gets wrong.
  defp scan_params(input), do: do_scan(input, %{})

  defp do_scan("", acc), do: {:ok, acc}

  defp do_scan(input, acc) do
    input = input |> String.trim_leading() |> String.trim_leading(",") |> String.trim_leading()

    if input == "" do
      {:ok, acc}
    else
      case Regex.run(~r/^([A-Za-z0-9_-]+)\s*=\s*"([^"]*)"/, input) do
        [matched, key, value] ->
          rest = String.slice(input, String.length(matched)..-1//1)
          do_scan(rest, Map.put(acc, String.downcase(key), value))

        nil ->
          {:error, {:malformed_signature_header, input}}
      end
    end
  end

  defp collect(headers, names) do
    names
    |> Enum.map(fn name ->
      case Map.fetch(headers, name) do
        {:ok, value} -> {:ok, {name, value}}
        :error -> {:error, {:missing_header, name}}
      end
    end)
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, pair}, {:ok, acc} -> {:cont, {:ok, [pair | acc]}}
      {:error, reason}, _ -> {:halt, {:error, reason}}
    end)
    |> case do
      {:ok, pairs} -> {:ok, Enum.reverse(pairs)}
      error -> error
    end
  end

  @doc """
  Generate a fresh RSA key pair. Returns `{private_pem, public_pem}`.
  """
  @spec generate_keypair() :: {String.t(), String.t()}
  def generate_keypair do
    private_key = :public_key.generate_key({:rsa, 2048, 65_537})
    entry = :public_key.pem_entry_encode(:RSAPrivateKey, private_key)
    private_pem = :public_key.pem_encode([entry])

    public_entry =
      :public_key.pem_entry_encode(:SubjectPublicKeyInfo, public_from_private(private_key))

    public_pem = :public_key.pem_encode([public_entry])

    {private_pem, public_pem}
  end

  defp public_from_private(rsa_private) do
    # RSAPrivateKey record: {:RSAPrivateKey, version, modulus, publicExponent, ...}
    {:RSAPrivateKey, _version, modulus, public_exponent, _, _, _, _, _, _, _} = rsa_private

    {:RSAPublicKey, modulus, public_exponent}
  end

  defp decode_private_key(pem) when is_binary(pem) do
    case :public_key.pem_decode(pem) do
      [{:RSAPrivateKey, _der, :not_encrypted} = entry | _] ->
        {:ok, :public_key.pem_entry_decode(entry)}

      [] ->
        {:error, :invalid_private_key}

      _ ->
        {:error, :unsupported_private_key}
    end
  end

  defp decode_public_key(pem) when is_binary(pem) do
    case :public_key.pem_decode(pem) do
      [{:SubjectPublicKeyInfo, _der, :not_encrypted} = entry | _] ->
        {:ok, :public_key.pem_entry_decode(entry)}

      [{:RSAPublicKey, _der, :not_encrypted} = entry | _] ->
        {:ok, :public_key.pem_entry_decode(entry)}

      [] ->
        {:error, :invalid_public_key}

      _ ->
        {:error, :unsupported_public_key}
    end
  end

  @doc """
  Compute the `Digest` header value for a body: `SHA-256=<base64>`.
  """
  @spec digest(binary()) :: String.t()
  def digest(body) when is_binary(body) do
    "SHA-256=" <> Base.encode64(:crypto.hash(:sha256, body))
  end
end
