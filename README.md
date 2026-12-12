# Amic

> *amic* is Catalan for "friend". In the Fediverse, friendship is subscription.

Amic monitors one or more ActivityPub instances, builds a graph of people connected by
subscriptions, shared subject matter, and conversations, and answers:

> **"Who should this person subscribe to next, and why?"**

See [`docs/PLAN.md`](docs/PLAN.md) for the full design and phase breakdown.

---

## Status

| Phase | Scope | State |
|---|---|---|
| **0 — Skeleton** | Graph, ranking engine, scoring, synthetic fixtures, CLI | ✅ **Complete** |
| **1 — Real ingest** | HTTP Signatures, depth-2 crawl, Postgres | ✅ **Complete** |
| 2 — Semantic | Language ID, LSA topic vectors, `pgvector` | Not started |
| 3 — Multi-instance | Per-host limiters, robots.txt, opt-out registry | Not started |
| 4 — JSON API | `GET /v1/suggestions`, `POST /v1/optout` | Not started |
| 5 — Accelerators | Rust NIF for nightly graph analytics | Not started |

---

## Layout

```
amic/
├── apps/
│   ├── amic_core/         # pure domain: graph, ranking, scoring. No I/O.
│   ├── amic_activitypub/  # AP client + HTTP Signatures
│   ├── amic_store/        # Ecto schemas, Postgres, graph loader
│   ├── amic_crawl/        # frontier, rate limiter, crawler, store behaviour
│   └── amic_cli/          # escript
└── docs/PLAN.md
```

`amic_core` has no Ecto and no HTTP. It takes a graph snapshot and returns ranked
suggestions, which keeps it property-testable and lets the ranking engine be swapped
for a Rust NIF later without touching anything else.

---

## Usage

```bash
cd apps/amic_cli
mix escript.build

# Fixture-only verbs (no database needed)
./amic_cli generate --out /tmp/graph.json --actors 50 --seed 42
./amic_cli suggest  --graph /tmp/graph.json --user actor1 --limit 10
./amic_cli explain  --graph /tmp/graph.json --from actor1 --to actor7

# Database-backed verbs (require Postgres)
cd ../..
mix ecto.create && mix ecto.migrate
cd apps/amic_cli
./amic_cli crawl      --seed https://mastodon.example/users/alice --depth 2
./amic_cli db-suggest --user https://mastodon.example/users/alice --limit 10
```

Example output:

```
Suggestions for actor1:

  1. actor19  (score 0.774)
       - shares subscriptions with you
       - posts about fediverse, music, photography
  2. actor9  (score 0.7326)
       - follows people you follow
       - shares subscriptions with you
```

---

## How ranking works

Three layers are unioned into one weighted graph:

| Layer | Edges | Source |
|---|---|---|
| **Social** | `follows` (directed) | following / followers collections |
| **Semantic** | actor → actor, weighted by topic overlap | post text → topic vectors |
| **Interaction** | replies, boosts, mentions | public post addressing |

Ranking is **seeded random walk with restart** (personalised PageRank) over that union:

```
r_next = (1 - d) * seed + d * (W * r_current)
```

Damping is applied to the *propagated* mass, so mass decays by `d` per hop and nearer
actors outrank distant ones. Because the walk is a sum of weighted edges, the explanation
for a suggestion is the top contributing signals — explainability by construction.

Stage two (`AmicCore.Score`) re-ranks the walk's candidates with explicit features
(shared subscriptions, co-follow, topic cosine, interaction strength, dampened
popularity) and produces the reason strings.

**Determinism.** Every traversal sorts by actor id before accumulating, so
floating-point addition is order-independent. Identical inputs always produce identical
output, which makes results cacheable and week-over-week diffable.

---

## Design decisions worth knowing

- **Elixir, not Rust.** The workload is network wait plus concurrency and backpressure,
  not CPU. Per-host rate limiters, Oban, and supervision come free from OTP. Rust is
  reserved for hot math behind `AmicCore.Rank.Engine` — a behaviour, so it is a drop-in
  accelerator rather than a rewrite. See `docs/PLAN.md` §2.
- **Opt-out is enforced at query time**, not only at ingest. `Graph.suggestable?/2`
  filters opted-out, non-discoverable, and inactive actors inside `rank/3`.
- **Language is a hard filter**, applied in the walk rather than the scorer.
- **Popularity is a negative signal**, so suggestions are not just the biggest accounts.

---

## Phase 1: crawling politely

### HTTP Signatures (`AmicActivitypub.Signature`)

Instances return `403` for unsigned requests, so signing is the default path. Requests
are signed with `(request-target)`, `host`, `date`, and `digest` using RSA-SHA256.
`verify/4` is the mirror image, used for inbound requests and by the test suite — so the
signing string construction is asserted against real cryptographic verification rather
than a string comparison.

### Per-host rate limiting (`AmicCrawl.RateLimiter`)

One `GenServer` holding a token bucket per host. Continuous refill, so a burst after idle
time is allowed but sustained hammering is not. Defaults are deliberately conservative:
one request per second per host with a burst of three.

This is the component that makes Amic a good citizen rather than a scraper, and it is the
main reason Elixir is the right language here.

### Frontier (`AmicCrawl.Frontier`)

Pure, depth-bounded BFS. Budgets are hard stops, not suggestions: `:max_depth`,
`:max_actors`, `:max_requests_per_host`. When a budget is exhausted the frontier reports
`:exhausted` rather than silently truncating. URLs on hosts that have hit their ceiling
are skipped, not consumed, so a later pass can pick them up.

### Crawler (`AmicCrawl.Crawler`)

Both collaborators are injected — `:client` (fetching) and `:store` (persistence) — so
traversal, budget, and politeness logic is tested without a network or a database.

**Rate limiting never blocks.** When a host is busy the crawler records the URL and stops
the pass, returning `stopped: :rate_limited` with the deferred URLs. Parking a worker on
a slow instance would starve every other instance.

Two behaviours worth noting, both found by tests:

- The crawler does **not** spend a request on an actor's `following` collection when the
  frontier would refuse to enqueue anything from it (`depth >= max_depth`).
- A `:rate_limited` result from the collection fetch **propagates** as the pass result
  rather than being swallowed, so the caller can reschedule instead of seeing a false
  `:exhausted`.

### Storage (`AmicStore`)

Postgres via Ecto. `actors` and `follows` tables; follows stored directed so the
"who follows them but not you" signal remains computable. `AmicStore.GraphLoader` is the
seam that keeps `amic_core` free of Ecto: it reads rows, projects them into plain structs,
and hands the result to the ranking engine.

`load_neighbourhood/2` walks out N hops in both directions, so the ranking sees co-follows
(which need inbound edges) as well as subscriptions. `depth` is the number of hops: depth 0
returns the seed alone, depth 1 the seed plus direct neighbours.

### Durable jobs (`AmicCrawl.Worker.CrawlActor`)

Crawls run as Oban jobs, so a node dying mid-crawl retries rather than losing work.

**Queue partitioning.** Jobs are enqueued on a queue derived from the actor's host
(`crawl_mastodon_social`), so a slow instance cannot starve the others. `queue_for/1` is
the single place that mapping lives.

**Snooze, never block.** When the rate limiter refuses, the worker returns
`{:snooze, seconds}` and lets Oban's scheduler do the waiting.

```bash
./amic_cli crawl --seed https://mastodon.social/users/alice --enqueue
```

Without `--enqueue` the crawl runs synchronously — handy for a one-off, but not durable.

### Databases

```bash
createdb amic_dev && createdb amic_test
mix ecto.migrate
MIX_ENV=test mix ecto.migrate
```

Connection settings come from `AMIC_DB_*` environment variables, defaulting to
`postgres/postgres@localhost`. Tests run against `amic_test` inside a sandbox
transaction, so they roll back and leave no residue.

### Live instance validation

```bash
mix run scripts/live_smoke.exs
```

Not part of `mix test` — it makes outbound requests to third-party servers.

**Result against real instances:**

| Instance | Unsigned | Signed | Following |
|---|---|---|---|
| fosstodon.org | 200 | **OK** | 12 entries parsed |
| mastodon.social | 401 | 503 | keyId unresolvable |
| hachyderm.io | 401 | 503 | keyId unresolvable |

Fosstodon accepts our signed request end-to-end and we parse a real `following`
collection from it, which is what demonstrates the wire format is correct.

The two 503s are **key discovery, not signing**. Mastodon verifies a request by
fetching `keyId` and checking the signature against the published public key. Our
placeholder `keyId` (`https://amic.example/actor#main-key`) does not resolve, so the
fetch fails. Local cryptographic verification of the same request returns
`{:ok, key_id}`, and fosstodon — which does not verify keyId — accepts it.

**To complete validation against strict instances,** host the Amic actor document at a
real HTTPS URL and point the `key_id` at its `#main-key`. No signing code needs to
change.


---

## Tests

```bash
mix test
```

151 tests:

| Suite | Covers |
|---|---|
| `amic_core` (46) | graph construction, edge accumulation, reweighting, walk convergence and determinism, opt-out and language filtering, feature computation, fixture round-tripping |
| `amic_activitypub` (31) | signature round-trip, tamper detection, header parsing with embedded commas, actor normalisation, collection pagination |
| `amic_store` (20) | changeset validation, uniqueness constraints, defaults, `GraphLoader` projection, directed edges, opt-out/non-discoverable/inactive flagging, neighbourhood depth semantics — all against real Postgres |
| `amic_crawl` (39) | rate limiter burst/refill/independence, frontier depth and per-host budgets, crawler traversal, depth bounding, rate-limit deferral, store failure resilience, Oban worker queue partitioning, job building, snooze-on-throttle, uniqueness |
| `amic_cli` (15) | argument handling for all five verbs, fixture loading, error paths |

Tests that touch the database run against `amic_test` inside a sandbox transaction.

