# Live crawl against real Fediverse instances.
#
# This is the one claim the test suite cannot make: every crawler test uses
# fakes, so nothing has ever verified that the politeness machinery behaves
# against real servers.
#
# Run manually:
#
#     mix run scripts/live_crawl.exs
#
# It is deliberately NOT part of `mix test`: it makes outbound requests to
# third-party servers.
#
# ## What it checks
#
#   1. robots.txt is fetched once per host and honoured
#   2. the per-host rate limiter and daily budget are consumed
#   3. actors and follow edges actually persist
#   4. a suggestion can be produced from the result
#
# ## Politeness
#
# One request per second per host, depth 1, a handful of actors, an identifying
# User-Agent. This is a probe, not a harvest.

alias AmicActivitypub.{Client, Signature}
alias AmicCrawl.{Crawler, RateLimiter, RobotsCache}
alias AmicStore.{Actor, CrawlBudget, Follow, GraphLoader, Repo}

{:ok, _} = Application.ensure_all_started(:amic_store)
{:ok, _} = Application.ensure_all_started(:amic_crawl)

seed = "https://fosstodon.org/users/kev"
host = "fosstodon.org"
key_path = "priv/keys/amic.pem"
key_id = "https://amic.example/actor#main-key"

unless File.exists?(key_path) do
  IO.puts("No key at #{key_path}. Generate one with the README snippet.")
  System.halt(1)
end

private_key = File.read!(key_path)

# Derive the matching public key so a local fetcher can serve it: keyId cannot
# resolve over DNS here, so strict instances would reject us on key discovery.
{:RSAPrivateKey, _v, modulus, exponent, _, _, _, _, _, _, _} =
  :public_key.pem_entry_decode(hd(:public_key.pem_decode(private_key)))

_public_pem =
  :public_key.pem_encode([
    :public_key.pem_entry_encode(:SubjectPublicKeyInfo, {:RSAPublicKey, modulus, exponent})
  ])

IO.puts("Live crawl probe")
IO.puts("seed: #{seed}\n")

# Reset state so the run is repeatable.
RobotsCache.clear()
RateLimiter.reset()
Repo.delete_all(Follow)
Repo.delete_all(Actor)
CrawlBudget.reset(host)

# 1. robots.txt, fetched once and cached.
IO.puts("1. robots.txt")

case AmicCrawl.Robots.check(seed, http_client: fn url ->
       case Req.get(url, retry: false, receive_timeout: 10_000) do
         {:ok, %Req.Response{status: s, body: b}} when s in 200..299 -> {:ok, b}
         {:ok, %Req.Response{status: s}} when s in [404, 410] -> {:ok, ""}
         {:ok, %Req.Response{status: s}} -> {:error, {:http_status, s}}
         {:error, r} -> {:error, {:http_error, r}}
       end
     end) do
  {:ok, %{allowed: allowed, crawl_delay: delay}} ->
    IO.puts("   allowed: #{allowed}   crawl_delay: #{inspect(delay)}")

  {:error, reason} ->
    IO.puts("   FAILED: #{inspect(reason)}")
end

# 2. The crawl itself.
IO.puts("\n2. crawl (depth 1, max 15 actors)")

{us, result} =
  :timer.tc(fn ->
    Crawler.crawl(seed,
      signing: [key_id: key_id, private_key: private_key],
      max_depth: 1,
      max_actors: 15,
      max_requests_per_host: 20
    )
  end)

case result do
  {:ok, r} ->
    IO.puts("   stopped:   #{r.stopped}")
    IO.puts("   actors:    #{r.actors}")
    IO.puts("   follows:   #{r.follows}")
    IO.puts("   blocked:   #{r.blocked} (robots.txt)")
    IO.puts("   deferred:  #{length(r.deferred)} (rate limited or budget)")
    IO.puts("   elapsed:   #{Float.round(us / 1_000_000, 1)}s")

  {:error, reason} ->
    IO.puts("   FAILED: #{inspect(reason)}")
end

# 3. What persisted.
IO.puts("\n3. persisted state")

IO.puts("   actors in db:  #{Repo.aggregate(Actor, :count)}")
IO.puts("   follows in db: #{Repo.aggregate(Follow, :count)}")
IO.puts("   budget used:   #{CrawlBudget.used(host)}")

# 4. Can we produce a suggestion from what we crawled?
IO.puts("\n4. suggestions from the live crawl")

case GraphLoader.load_neighbourhood(seed, 2) do
  {:ok, graph} ->
    IO.puts("   graph: #{AmicCore.Graph.size(graph)} actors, #{AmicCore.Graph.edge_count(graph)} edges")

    case AmicCore.Rank.Walk.rank(graph, seed, limit: 5) do
      {:ok, candidates} ->
        results = AmicCore.Score.rerank(graph, seed, candidates, limit: 3)

        if results == [] do
          IO.puts("   no suggestions (expected with a tiny crawl)")
        else
          Enum.each(results, fn {actor, score, reasons} ->
            IO.puts("   #{actor} (#{Float.round(score, 3)}): #{Enum.join(reasons, "; ")}")
          end)
        end

      other ->
        IO.puts("   rank failed: #{inspect(other)}")
    end

  {:error, reason} ->
    IO.puts("   load failed: #{inspect(reason)}")
end

_ = Client
_ = Signature
IO.puts("\nDone.")
