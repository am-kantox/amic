defmodule AmicLiveSmoke do
  @moduledoc """
  A bounded, non-destructive federation probe using the configured persistent
  identity. Never run automatically in CI: this contacts a real remote server.

  Run with `mix run scripts/live_smoke.exs` or with a production release:
  `bin/amic eval 'Code.eval_file("/path/to/scripts/live_smoke.exs")'`.

  AMIC_PROBE_ACTOR overrides the default mastodon.social actor URL. No actors
  or edges are written, no activities are delivered, and no keys are generated.
  """

  alias AmicActivitypub.{Client, Signature, Signing}

  def run do
    {:ok, _} = Application.ensure_all_started(:amic_activitypub)
    [_ | _] = Signing.options()
    url = System.get_env("AMIC_PROBE_ACTOR", "https://mastodon.social/users/Gargron")

    unless Client.safe_url?(url) and URI.parse(url).scheme == "https" do
      raise "AMIC_PROBE_ACTOR must be a public HTTPS actor URL"
    end

    IO.puts("Federation probe: #{url}")
    IO.puts("keyId: #{Keyword.fetch!(Signing.options(), :key_id)}")

    unsigned = Client.fetch_actor(url, private_key: nil, http_client: &fetch/3)
    IO.puts("Unsigned actor result: #{result_label(unsigned)}")

    case Client.fetch_actor(url, http_client: &fetch/3) do
      {:ok, actor} ->
        IO.puts("Signed actor accepted: #{actor.id}")
        probe_following(actor.following)

      {:error, reason} ->
        IO.puts("Signed actor rejected: #{inspect(reason)}")
        System.halt(1)
    end
  end

  defp fetch(url, headers, _opts) do
    Process.sleep(1_100)
    uri = URI.parse(url)
    path = if uri.query, do: "#{uri.path}?#{uri.query}", else: uri.path || "/"

    if Map.has_key?(headers, "signature") do
      public_key = Application.fetch_env!(:amic_api, :public_key_pem)
      {:ok, _} = Signature.verify("GET", path, headers, public_key)
    end

    case Req.get(url,
           headers: Map.to_list(headers),
           retry: false,
           redirect: false,
           receive_timeout: 15_000
         ) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        IO.puts("GET #{url}: HTTP #{status}")
        {:ok, body}

      {:ok, %{status: status, body: body}} ->
        IO.puts("GET #{url}: HTTP #{status}#{error_detail(body)}")
        {:error, {:http_status, status}}

      {:error, error} ->
        {:error, {:http_error, Exception.message(error)}}
    end
  end

  defp error_detail(%{"error" => error}) when is_binary(error),
    do: " — " <> String.slice(error, 0, 300)

  defp error_detail(_), do: ""

  defp probe_following(nil), do: IO.puts("No following collection advertised.")

  defp probe_following(url) do
    case Client.fetch_collection(url, max_pages: 1, http_client: &fetch/3) do
      {:ok, items} ->
        IO.puts("Signed following root accepted (#{length(items)} inline items).")

      {:error, reason} ->
        IO.puts("Signed actor accepted, but following unavailable: #{inspect(reason)}")
    end
  end

  defp result_label({:ok, _}), do: "accepted (this endpoint may not require signatures)"
  defp result_label({:error, reason}), do: inspect(reason)
end

AmicLiveSmoke.run()
