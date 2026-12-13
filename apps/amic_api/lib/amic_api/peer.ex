defmodule AmicApi.Peer do
  @moduledoc """
  Peer aggregators: publishing our summary and fetching theirs.

  Federated Amic means aggregators helping each other. An instance with a large
  corpus can tell a smaller one what it knows — but only in aggregate, because
  sharing a graph would leak who follows whom.

  `AmicCore.Summary` defines what may cross the boundary; this module moves it.

  ## Politeness

  Fetching a peer's summary goes through the same rate limiter as crawling: a
  peer is another host, and hammering it is no more acceptable because it speaks
  the same protocol.

  ## Trust

  Nothing here authenticates a peer. A summary is public and self-describing, and
  `AmicCore.Summary.from_map/1` rejects payloads carrying actor-level data. A
  peer that lies about its topic distribution misleads only itself — summaries
  are used to *inform* ranking, never to decide it.
  """

  alias AmicActivitypub.Client
  alias AmicCrawl.RateLimiter
  alias AmicCore.Summary

  require Logger

  @doc """
  Build our own summary for publication.

  ## Options

    * `:aggregator` — our actor id
    * `:k` — k-anonymity floor (default `5`)
  """
  @spec ours(keyword()) :: Summary.t()
  def ours(opts \\ []) do
    graph = AmicStore.GraphLoader.load(include_topics: true)

    Summary.build(graph,
      aggregator: Keyword.get(opts, :aggregator, aggregator_id()),
      k: Keyword.get(opts, :k, 5)
    )
  end

  @doc """
  Fetch a peer's summary.

  ## Options

    * `:http_client` — `(url -> {:ok, body} | {:error, reason})`
    * `:rate_limiter` — limiter to consult before fetching
  """
  @spec fetch(String.t(), keyword()) :: {:ok, Summary.t()} | {:error, term()}
  def fetch(url, opts \\ []) do
    limiter = Keyword.get(opts, :rate_limiter, RateLimiter)
    host = host_of(url)

    case RateLimiter.acquire(host, server: limiter) do
      {:error, :rate_limited, _} ->
        {:error, :rate_limited}

      :ok ->
        with {:ok, body} <- get(url, opts),
             {:ok, decoded} <- decode(body),
             {:ok, summary} <- Summary.from_map(decoded) do
          {:ok, summary}
        end
    end
  end

  @doc """
  Fetch several peers and merge what they know.

  A peer that fails is skipped rather than aborting the merge: one unreachable
  aggregator should not cost us the knowledge of the others.
  """
  @spec fetch_and_merge([String.t()], keyword()) :: Summary.t()
  def fetch_and_merge(urls, opts \\ []) do
    urls
    |> Enum.map(&fetch(&1, opts))
    |> Enum.flat_map(fn
      {:ok, summary} ->
        [summary]

      {:error, reason} ->
        Logger.warning("amic: could not fetch peer summary: #{inspect(reason)}")
        []
    end)
    |> Summary.merge()
  end

  defp get(url, opts) do
    client = Keyword.get(opts, :http_client, &Client.get_json/2)
    client.(url, [])
  end

  defp decode(body) when is_map(body), do: {:ok, body}

  defp decode(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      {:ok, _} -> {:error, :invalid_summary}
      {:error, reason} -> {:error, {:invalid_json, reason}}
    end
  end

  defp decode(_), do: {:error, :invalid_summary}

  defp host_of(url) do
    case URI.parse(url) do
      %URI{host: nil} -> "unknown"
      %URI{host: host} -> host
    end
  end

  defp aggregator_id do
    Application.get_env(:amic_api, :aggregator_id, "https://amic.example/actor")
  end
end
