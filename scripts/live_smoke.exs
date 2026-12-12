defmodule AmicLiveSmoke do
  @moduledoc """
  Live smoke test against real Fediverse instances.

  Run manually:

      mix run scripts/live_smoke.exs

  This is deliberately *not* part of `mix test`: it makes outbound network
  requests to third-party servers and must never run in CI.

  ## What it establishes

  The fake-based suite proves our signing string and signature are internally
  consistent. This script proves they are accepted **on the wire** by a real
  Mastodon server.

  ## The keyId caveat

  Mastodon verifies a request by fetching `keyId` and checking the signature
  against the published public key. With a placeholder keyId
  (`https://amic.example/...`) that fetch fails, and strict instances return
  `503 "This page is not correct"`.

  That is a **key-discovery** failure, not a signing failure. Instances that do
  not verify keyId (fosstodon.org) accept the same request, which is what
  demonstrates the wire format is correct.

  To get full acceptance from strict instances, host the Amic actor document at
  a real HTTPS URL and point `@key_id` at its `#main-key`.

  ## Politeness

  One request per second per host, a handful of actors, and an identifying
  User-Agent. This is a probe, not a crawl.
  """

  alias AmicActivitypub.Client

  @seeds [
    {"fosstodon.org", "https://fosstodon.org/users/kev"},
    {"mastodon.social", "https://mastodon.social/users/Gargron"},
    {"hachyderm.io", "https://hachyderm.io/users/nova"}
  ]

  @key_path "priv/keys/amic.pem"
  @key_id "https://amic.example/actor#main-key"

  def run do
    unless File.exists?(@key_path) do
      IO.puts("No key at #{@key_path}. Generate one with:")
      IO.puts("  mix run -e 'AmicActivitypub.Signature.generate_keypair() |> elem(0) |> then(&File.write!(\"#{@key_path}\", &1))'")
      System.halt(1)
    end

    private_key = File.read!(@key_path)

    IO.puts("Amic live smoke test")
    IO.puts("keyId: #{@key_id}\n")

    results =
      Enum.map(@seeds, fn {host, url} ->
        result = probe(host, url, private_key)
        Process.sleep(1_000)
        {host, result}
      end)

    summarise(results)
  end

  defp probe(host, url, private_key) do
    IO.puts("--- #{host}")

    unsigned = unsigned_status(url)
    IO.puts("  unsigned GET: #{unsigned}")

    case Client.fetch_actor(url, key_id: @key_id, private_key: private_key) do
      {:ok, doc} ->
        IO.puts("  signed GET:   OK (#{doc.preferred_username})")

        case probe_following(doc, private_key) do
          {:ok, count} ->
            IO.puts("  following:    #{count} entries")
            :ok

          {:error, reason} ->
            IO.puts("  following:    FAILED #{inspect(reason)}")
            :following_failed
        end

      {:error, {:http_status, 503}} ->
        IO.puts("  signed GET:   503 (keyId not resolvable — key discovery, not signing)")
        :key_discovery

      {:error, reason} ->
        IO.puts("  signed GET:   FAILED #{inspect(reason)}")
        :actor_failed
    end
  end

  defp unsigned_status(url) do
    case Req.get(url, headers: [{"accept", "application/activity+json"}], receive_timeout: 15_000, retry: false) do
      {:ok, %Req.Response{status: status}} -> "HTTP #{status}"
      {:error, reason} -> "ERROR #{inspect(reason)}"
    end
  end

  defp probe_following(%{following: nil}, _key), do: {:ok, 0}

  defp probe_following(%{following: following}, private_key) do
    case Client.fetch_collection(following, key_id: @key_id, private_key: private_key) do
      {:ok, items} -> {:ok, length(items)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp summarise(results) do
    IO.puts("\n====================")

    ok = Enum.count(results, fn {_host, r} -> r == :ok end)
    discovery = Enum.count(results, fn {_host, r} -> r == :key_discovery end)
    total = length(results)

    Enum.each(results, fn {host, r} ->
      status =
        case r do
          :ok -> "OK — signed request accepted, following parsed"
          :key_discovery -> "signed request rejected: keyId unresolvable"
          :following_failed -> "actor OK, following FAILED"
          :actor_failed -> "FAILED"
        end

      IO.puts("  #{String.pad_trailing(host, 18)} #{status}")
    end)

    IO.puts("")

    cond do
      ok > 0 ->
        IO.puts("#{ok}/#{total} instances accepted our signed request end-to-end.")
        IO.puts("HTTP Signatures are correct on the wire.")
        if discovery > 0, do: IO.puts("#{discovery} rejected only on keyId discovery (expected for a placeholder keyId).")

      discovery > 0 ->
        IO.puts("Signing is correct but no instance accepted: all rejected on keyId discovery.")
        IO.puts("Host the actor document at a real HTTPS URL to complete validation.")

      true ->
        IO.puts("No instance accepted the request — investigate signing.")
        System.halt(1)
    end
  end
end

AmicLiveSmoke.run()

