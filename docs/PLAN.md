# Amic — Design Plan

> *amic* is Catalan for "friend". In the Fediverse, friendship is subscription.

Amic monitors one or more ActivityPub instances, builds a graph of people connected by
subscriptions, shared subject matter, and conversations, and answers the question:

> **"Who should this person subscribe to next, and why?"**

---

## Locked decisions

| Decision | Choice | Rationale |
|---|---|---|
| Core language | **Elixir / OTP** | Workload is network-wait + concurrency + backpressure, not CPU. Per-host rate limiters, Oban, supervision come free. |
| Rust | **Reserved as an optional NIF/sidecar** | Only for hot math (embedding inference, batch PageRank/community detection). Gated behind a behaviour + profiling. |
| Packaging | **Umbrella: library + CLI first, service later** | `amic_core` stays pure and swappable. |
| Primary interface | **JSON API** (GraphQL deferred) | v1 ships CLI; API in Phase 4 over the same core. |
| Data policy | **Polite by default** | Public posts only, robots.txt, per-host rate limits, store derived features + `content_hash` (not bodies), first-class opt-out registry. |
| Semantic layer v1 | **Hash-based / LSA topic vectors, pure Elixir** | Zero external deps. Swap in a real embedding model behind `Amic.Nlp.Embedder` later. |
| Crawl scope v1 | **Depth 2 from seed user** | Bounded and cheap. Configurable. |

---

## 1. Core insight

This is a **recommendation graph** problem, not a crawler problem. Define the graph schema
and the ranking function first; build the smallest crawler that can feed it. The crawler is
replaceable — the graph and the ranking are the product.

### Three layered graphs

| Layer | Nodes | Edges | Source |
|---|---|---|---|
| **L0 — Social** | actors | `follows` (directed), `mutual` (derived) | `following` / `followers` collections |
| **L1 — Semantic** | actors, topics | `posts_about` (actor → topic, weighted) | post text → topic vectors |
| **L2 — Interaction** | actors | `replied_to`, `boosted`, `mentioned`, `same_thread` | public post addressing |

### Ranking = seeded random walk with restart

A personalised PageRank over the **weighted union** of all three layers, seeded at the
requested user. One algorithm covers "friends of friends", "people who talk about the same
things", and "people in the same conversations", with one tuning knob per layer.

Because the walk is a **sum of weighted edges**, the explanation is literally the top
contributing paths — explainability by construction, no separate XAI machinery.

Two-stage pipeline:
1. **Walk** → cheap, high recall (top ~200 candidates).
2. **Feature re-rank** → precision + explanation strings (top K).
3. **MMR diversity pass** → no 10 near-identical accounts; cap per-instance results.

---

## 2. Why Elixir, not Rust

**What the workload actually is.** 20 instances, ~200k–2M actors, 10–50M posts. Crawling is
~99% network wait. Ranking one user is a graph walk over a few hundred thousand nodes —
milliseconds. There is no CPU bottleneck on the critical path.

**What Rust would cost.** Oban (durable, retryable, per-queue-partitioned crawl jobs),
OTP supervision, and a per-host rate limiter in ~30 lines of `GenServer` all become
hand-rolled infrastructure.

**Where Rust genuinely wins — planned for, not hand-waved:**

1. **Embedding inference** — real sentence-embedding model locally (`candle` / `ort`) is a
   tensor hot loop. NIF or sidecar.
2. **Bulk graph analytics** — PageRank / connected components / community detection over
   50M edges, nightly. `petgraph` + rayon beats pure Elixir 20–50×. Clean batch boundary.
3. **HTML → text + language ID** at volume, if `Floki` + `Niffler` stops being enough.

**Architectural consequence:** `Amic.Rank.Engine` is a **behaviour** with a pure-Elixir
reference implementation. Rust becomes a drop-in accelerator for one module, not a rewrite.
This is the single most important decision in the plan.

**Honest counter-argument:** single static binary, no Postgres, no Redis, Raspberry-Pi
deployable — Rust + SQLite would be operationally nicer. Elixir still ships a fine
escript/release, and the library+CLI shape is exactly what makes the swap-to-Rust-later
story work.

---

## 3. Package architecture

```
amic/
├── apps/
│   ├── amic_core/          # pure domain: graph schema, ranking, scoring. NO I/O.
│   ├── amic_activitypub/   # AP client: fetch actor, collections, posts. Rate-limited.
│   ├── amic_crawl/         # Oban workers, frontier, politeness, robots.txt
│   ├── amic_store/         # Ecto schemas + Postgres (graph in adjacency tables)
│   ├── amic_nlp/           # language ID, topic extraction, embeddings (behaviour)
│   └── amic_cli/           # escript: amic crawl, amic suggest, amic explain
└── apps/amic_api/          # (Phase 4) JSON API over the same core
```

**`amic_core` must stay pure** — no Ecto, no HTTP. Takes a graph snapshot, returns ranked
suggestions. Trivially testable with property-based tests, and swappable to Rust.

---

## 4. Data model

Postgres 18. Graph in adjacency tables, not a graph DB — at this scale recursive CTEs and
`pgvector` beat a separate graph DB's operational cost. Revisit above ~100M edges.

```sql
actors(id, ap_id, host, preferred_username, display_name,
       summary_embedding, langs[], discoverable, indexed_at, opted_out)

follows(follower_id, followee_id, source)        -- source: 'ap' | 'inferred'

actor_topics(actor_id, topic_id, weight)         -- L1

interactions(src_id, dst_id, kind, count, last_seen)  -- L2: reply|boost|mention

posts(id, actor_id, published_at, langs[], topics[], content_hash)
```

**Key choices:**

- **`content_hash` instead of raw text.** Polite policy: store hash + derived topics, not
  bodies. Re-embedding requires re-crawl — acceptable trade. Config switch
  `:store_post_text` for those who want otherwise.
- **`opted_out` is first-class**, checked at ingest **and** at query time. An opted-out user
  vanishes from suggestions, not just from crawling.
- **`follows` stored directed** even though we mostly use mutual. Directed data enables
  "who follows them but not you" — a very strong "missing follow" signal.
- **`discoverable: false` / `indexable: false`** actors skipped at ingest.

---

## 5. Ranking signals

| Signal | Weight intuition | Why |
|---|---|---|
| Mutual subscriptions (Jaccard of follow sets) | high | strongest, cheapest |
| Co-follow (both follow X, you don't follow them) | high | "missing follow" |
| Topic cosine similarity (`pgvector`) | medium | subject matter |
| Language overlap | **hard filter by default** | cheap, high precision |
| Interaction proximity | medium | real affinity |
| Second-degree reach via random walk | medium | the graph part |
| Recency / activity | low, as **penalty** for dead accounts | don't suggest abandoned accounts |
| Popularity | **negative** (dampen) | avoid only mega-accounts |

**Cold start:** <5 follows → fall back to pure topic + language similarity within the
crawled corpus, and report low confidence explicitly.

---

## 6. Crawling & politeness (non-negotiable)

- **Per-host rate limiter** — one `GenServer` per host, token bucket, concurrency 1–2.
  This is the entire reason Elixir is right.
- **`robots.txt`** fetched and cached, honoured for any non-AP endpoint.
- **HTTP Signatures** with an `amic` actor — instances 403 unsigned requests. Real work;
  budget Phase 1 for it, test against 3 real instances early.
- **Frontier** — Oban queue, exponential backoff, per-host queue partitioning so one slow
  instance can't starve the rest.
- **Budget caps** — `max_actors`, `max_depth`, `max_requests_per_host_per_hour`: hard stops.
- **Identification** — clear `User-Agent` with a URL explaining what Amic is and how to opt
  out. The etiquette difference between a good citizen and a scraper.

---

## 7. Phased delivery

| Phase | Scope | Deliverable |
|---|---|---|
| **0 — Skeleton** ✅ | Umbrella, `amic_core` graph structs, ranking behaviour, synthetic graph generator, property tests | `amic suggest --graph fixture.json --user alice` on fake data |
| **1 — Real ingest** ✅ | HTTP Signatures, depth-2 following graph from one instance, Postgres | Real suggestions from a single instance |
| **2 — Semantic** ✅ | Language ID, topic vectors, semantic edges | Language filtering + topic similarity |
| **3 — Specification** ✅ | FEP-7e9f, request model, LLM plug | Interoperable wire format |
| **4 — HTTP API** ✅ | Spec endpoints, opt-out registry | Consumable by Fediverse clients |
| **5 — AP inbox** ✅ | Signature verification, inbox delivery, opt-out authorisation | The spec's REQUIRED delivery path |
| **6 — Politeness** ✅ | robots.txt (with `Crawl-delay` applied), persistent daily budgets | Polite multi-instance operation |
| **7 — Profiling** ✅ | Ranking profiled; adjacency indexes and mass pruning | Measured, not guessed |
| **8 — Rust NIF** ✅ | Walk implemented in Rust; measured and **not** enabled by default | The accelerator, correctly sized |
| **9 — Observability** ✅ | Budget visibility, CI benchmarks | Operable and regression-guarded |
| 10 — Rust graph store | Build once in Rust, query many times | **Postponed** until scale demands |

### What is *not* done

The phase table above covers the plan's spine. Several items from §8 (Ideas
worth building) were never started, and one §9 risk is still open:

| Item | Status |
|---|---|
| Bridge / echo-chamber-breaking suggestions (§8.2) | **Not built** — the plan called this a candidate headline feature |
| Reciprocity-aware suggestions (§8.3) | **Not built** — highest-conversion suggestion type |
| "Why not" negative explanations (§8.1) | **Not built** |
| Instance health as a ranking input (§8.4) | **Not built** |
| `amic explain alice bob` path search (§8.8) | Partial — `explain` shows a direct edge only, not shortest paths |
| Federated Amic (§8.7) | Out of scope (v2+) |
| Live multi-instance crawl | **Never run** — all crawler tests use fakes. §9's "test 3 real instances early" was only done for signature acceptance, not for a real crawl |
| `pgvector` column | Deliberately not used; sparse `actor_topics` instead (see Phase 2) |



### Phase 5 notes: what profiling actually found

The plan gated the Rust accelerator on profiling. Profiling found three real
problems and one honest conclusion.

**1. Neighbour lookups were O(E), not O(degree).** `out_neighbours/2`,
`in_neighbours/2` and `out_edges/2` scanned every edge in the graph. The walk
calls `out_edges/2` once per node per iteration, making each iteration O(V·E).
Fixed by maintaining `out_index` and `in_index` alongside the edge map, updated
in `add_edge/5` and `put_edge/4` and rebuilt in `reweight/1`.

**2. Redundant per-node sorting.** `propagate/4` sorted each node's edges on
every iteration. The out-index order is already stable for a given graph, so the
sort bought no determinism and cost O(deg log deg) per node per iteration.
Removed.

**3. The walk touches the whole reachable graph.** A personalised walk spreads
probability everywhere, so cost scales with graph size, not with the
neighbourhood that matters. Added relative mass pruning
(`:walk_prune_ratio`, default `1.0e-3`).

Measured on a 5000-actor, 15k-edge graph:

| Ratio | Time | Top-20 overlap with exact |
|---|---|---|
| 0.0 (exact) | 307 ms | 20/20 |
| 1.0e-3 | 27 ms | 18/20 |
| 1.0e-2 | 1.8 ms | 14/20 |

The default is `1.0e-3`: an 11× speedup for a tail-only disturbance. The
trade-off is pinned by `WalkPerformanceTest`, so changing it is a deliberate
decision rather than an accident.

**Conclusion: the Rust accelerator is now justified.** After the fixes, the walk
is still the dominant cost and still scales with graph size — exactly the
batch/CPU-bound shape the original plan said would warrant a NIF. Profiling
turned "we might need Rust" into "we know where Rust would go".

### Phase 1 notes

Delivered as `amic_activitypub`, `amic_store`, and `amic_crawl`, with `crawl` and
`db-suggest` verbs added to the CLI.

The HTTP Signatures spike (the plan's riskiest item) was done first and is covered by
cryptographic round-trip tests rather than string comparisons.

Two defects found during Phase 1, both by tests:

1. **`verify/4` mishandled the `(request-target)` pseudo-header.** It passed the parsed
   header list straight into the header-map lookup, so verification failed with
   `{:missing_header, "(request-target)"}` instead of validating. Fixed by stripping the
   pseudo-header before lookup.
2. **The crawler spent a request on `following` at `max_depth`.** `visit/5` fetched and
   persisted the collection even when the frontier would refuse to enqueue anything,
   wasting a request and violating the depth budget. Fixed by short-circuiting at
   `depth >= max_depth`.

A third issue was a design flaw rather than a bug: the crawler was hard-wired to
`AmicStore.Repo`, making traversal untestable without a database. Persistence is now
behind the `AmicCrawl.Store` behaviour, mirroring the injected client.

---

## 8. Ideas worth building

Status as of the last phase. The plan proposed these; this is what happened.

| # | Idea | Status |
|---|---|---|
| 1 | **"Why not" / negative explanations** | ✅ **Built** — `AmicCore.Explain`, `amic why-not`, `GET /v1/why-not/:ap_id/:actor`. Eleven distinct reasons, ordered most-fundamental first. |
| 2 | **Bridges / echo-chamber breaking** | ✅ **Built** — `AmicCore.Bridge` over `AmicCore.Graph.Betweenness`. High betweenness × low overlap. `amic bridges`, `POST /v1/bridges`. |
| 3 | **Reciprocity-aware suggestions** | ✅ **Built** — `AmicCore.Reciprocity`. One-way inbound follows, with interaction and subject tiebreakers. `amic reciprocal`, `POST /v1/reciprocal`. |
| 4 | **Instance health as a ranking input** | ❌ **Not built** — no instance-health signal exists. |
| 5 | **Explainable by construction** | ✅ **Built** — `AmicCore.Score` emits reasons from the contributing signals; `Explain` covers the negative case. |
| 6 | **Deterministic, seeded ranking** | ✅ **Built** — sorted traversal, fixed-stride sampling in betweenness, and `WalkPerformanceTest` pinning the pruning trade-off. |
| 7 | **Federated Amic** | ❌ **Not built** — v2+ by design; the schema was kept compatible. |
| 8 | **`amic explain alice bob`** | ✅ **Built** — `AmicCore.Graph.Paths` (weighted Dijkstra over inverted weights), rendered by `amic explain`. Prefers a strong multi-hop route over a weak shortcut. |
| 9 | **Opt-out via ActivityPub** | ✅ **Built** — `amic:OptOut` in FEP-7e9f, enforced on the inbox with signature checking, plus a first-class registry. |
| 10 | **Never suggest accounts already followed or blocked** | ✅ **Built** — `Graph.suggestable?/2` plus the `:already_followed` filter, both explicitly tested. |

### What is genuinely outstanding

- **Instance health as a ranking input** (#4) — the one idea never started.
- **Federated Amic** (#7) — deliberately deferred.
- **Rust-owned graph store** — postponed by decision; the NIF measurements showed
  it is the only shape where Rust wins, but the Elixir engine is fast enough at
  current scale.

---

## 9. Risks

| Risk | Mitigation | Outcome |
|---|---|---|
| HTTP Signatures fiddly, instances 403 | Phase 1 spike; test 3 real instances early | **Realised.** fosstodon accepted; mastodon.social and hachyderm rejected on `keyId` discovery, not signing. Documented as a deployment concern. |
| Postgres graph queries slow at 50M edges | Recursive CTE benchmarks in Phase 2; Rust batch job is the escape hatch | **Not yet exercised** — no corpus near that size. |
| Embedding API cost | Local model via NIF, or LSA topic vectors as cheap fallback (v1 choice) | **Avoided** — lexicon-based topic vectors, no external calls. |
| Ethical blowback from crawling | All of §6 + public opt-out page from day one | **Mitigated** — robots.txt honoured (6 real blocks observed live), per-host limits, daily budgets, signature-verified opt-out. |
| Scope creep into a full Fediverse client | `amic_core` stays pure; API is read-only | **Held** — `amic_core` has no Ecto and no HTTP. |

### Risks that materialised which the plan did not anticipate

1. **Req retrying 5xx.** The HTTP client retried `503`s by default, hammering
   servers already struggling — the opposite of the project's purpose. Found
   only by a live crawl; fixed with `retry: false`.
2. **One throttled host stopping the whole crawl.** Any single rate-limited host
   ended the run, so depth 2 was never reached. Found only by a multi-host live
   crawl; fixed by deferring and continuing.
3. **Silent persistence failure.** `function_exported?/3` returns false for an
   unloaded module, so the first deferred-queue implementation wrote nothing and
   reported no error.

All three were invisible to 600+ passing tests. Fakes reproduce the *shape* of
failure but not its *distribution*.

