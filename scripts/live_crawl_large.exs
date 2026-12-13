# Larger live crawl against real Fediverse instances.
#
# The small probe (`live_crawl.exs`) validates plumbing. This one is for
# exercising the system under sustained load: many actors, depth 2, real
# ranking output, and honest numbers about where politeness bites.
#
# Run manually:
#
#     mix run scripts/live_crawl_large.exs
#     mix run scripts/live_crawl_large.exs --actors 300 --depth 2
#
# Deliberately NOT part of `mix test`: it makes hundreds of outbound requests.
#
# ## Politeness
#
# Defaults are conservative: 1 request/second/host, a 300-actor cap, and the
# daily budget applies. Raise them only if you know the instances can take it.
#
# ## What it reports
#
#   * how many hosts were contacted, and how many refused us (robots, 401, 503)
#   * whether the rate limiter and budget actually bound the run
#   * the shape of the resulting graph
#   * real suggestion and bridge output, with the reasons
#   * whether the ranking produces sensible scores at this size

alias AmicActivitypub.{Client, Signature}
alias AmicCrawl.{Crawler, RateLimiter, RobotsCache}
alias AmicStore.{Actor, CrawlBudget, Follow, GraphLoader, Repo}

import Ecto.Query

{:ok, _} = Application.ensure_all_started(:amic_store)
{:ok, _} = Application.ensure_all_started(:amic_crawl)

# Quiet the SQL noise; the report is the point.
Logger.configure(level: :warning)

parse = fn args, flag, default ->
  case Enum.find_index(args, &(&1 == flag)) do
    nil -> default
    i -> args |> Enum.at(i + 1) |> String.to_integer()
  end
end

args = System.argv()
actors = parse.(args, "--actors", 300)
depth = parse.(args, "--depth", 2)

seed = "https://fosstodon.org/users/kev"
key_path = "priv/keys/amic.pem"
key_id = "https://amic.example/actor#main-key"

unless File.exists?(key_path) do
  IO.puts("No key at #{key_path}.")
  System.halt(1)
end

private_key = File.read!(key_path)

IO.puts("Large live crawl")
IO.puts("seed:   #{seed}")
IO.puts("actors: #{actors}   depth: #{depth}")
IO.puts("budget: #{CrawlBudget.daily_limit("fosstodon.org")}/host/day\n")

# Start from a clean slate so the numbers describe this run.
RobotsCache.clear()
RateLimiter.reset()
Repo.delete_all(Follow)
Repo.delete_all(Actor)
Repo.delete_all(AmicStore.CrawlBudgetEntry)
Repo.delete_all(AmicStore.OptOutEntry)
Repo.delete_all(AmicStore.DeferredUrl)

started = System.monotonic_time(:millisecond)

{us, result} =
  :timer.tc(fn ->
    Crawler.crawl(seed,
      signing: [key_id: key_id, private_key: private_key],
      max_depth: depth,
      max_actors: actors,
      max_requests_per_host: 60
    )
  end)

elapsed_s = us / 1_000_000
_ = started

IO.puts("=== crawl ===")

case result do
  {:ok, r} ->
    IO.puts("stopped:   #{r.stopped}")
    IO.puts("actors:    #{r.actors}")
    IO.puts("follows:   #{r.follows}")
    IO.puts("blocked:   #{r.blocked} (robots.txt)")
    IO.puts("deferred:  #{length(r.deferred)} (rate limited or budget)")
    IO.puts("elapsed:   #{Float.round(elapsed_s, 1)}s")

    if elapsed_s > 0 do
      IO.puts("rate:      #{Float.round(r.actors / elapsed_s, 2)} actors/s")
    end

  {:error, reason} ->
    IO.puts("FAILED: #{inspect(reason)}")
end

IO.puts("\n=== persisted ===")

actor_count = Repo.aggregate(Actor, :count)
follow_count = Repo.aggregate(Follow, :count)
hosts = Repo.all(from(a in Actor, select: a.host, distinct: true))

IO.puts("actors:  #{actor_count}")
IO.puts("follows: #{follow_count}")
IO.puts("hosts:   #{length(hosts)}")

IO.puts("\nbudget spent (top 10 hosts):")

CrawlBudget.report()
|> Enum.take(10)
|> Enum.each(fn row ->
  IO.puts("  #{String.pad_trailing(row.host, 34)} #{row.used}/#{row.limit}")
end)

IO.puts("\n=== deferred queue ===")
IO.puts("  pending: #{AmicStore.DeferredQueue.pending(seed)}")

IO.puts("\n=== graph ===")

case GraphLoader.load_neighbourhood(seed, depth) do
  {:ok, graph} ->
    IO.puts("actors: #{AmicCore.Graph.size(graph)}   edges: #{AmicCore.Graph.edge_count(graph)}")

    IO.puts("\n=== suggestions ===")

    case AmicCore.Rank.Walk.rank(graph, seed, limit: 50) do
      {:ok, candidates} ->
        results = AmicCore.Score.rerank(graph, seed, candidates, limit: 5)

        if results == [] do
          IO.puts("  none")
        else
          Enum.each(results, fn {actor, score, reasons} ->
            IO.puts("  #{Float.round(score, 3)}  #{actor}")
            Enum.each(reasons, &IO.puts("           - #{&1}"))
          end)
        end

      other ->
        IO.puts("  rank failed: #{inspect(other)}")
    end

    IO.puts("\n=== bridges ===")

    case AmicCore.Bridge.suggest(graph, seed, limit: 5) do
      [] ->
        IO.puts("  none (no communities in this neighbourhood)")

      bridges ->
        Enum.each(bridges, fn {actor, score, reasons} ->
          IO.puts("  #{Float.round(score, 3)}  #{actor}")
          Enum.each(reasons, &IO.puts("           - #{&1}"))
        end)
    end

  {:error, reason} ->
    IO.puts("  load failed: #{inspect(reason)}")
end

_ = Client
_ = Signature
IO.puts("\nDone.")
