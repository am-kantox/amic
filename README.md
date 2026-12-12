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
| 1 — Real ingest | HTTP Signatures, depth-2 crawl, Postgres | Not started |
| 2 — Semantic | Language ID, LSA topic vectors, `pgvector` | Not started |
| 3 — Multi-instance | Per-host limiters, robots.txt, opt-out registry | Not started |
| 4 — JSON API | `GET /v1/suggestions`, `POST /v1/optout` | Not started |
| 5 — Accelerators | Rust NIF for nightly graph analytics | Not started |

---

## Layout

```
amic/
├── apps/
│   ├── amic_core/   # pure domain: graph, ranking, scoring. No I/O.
│   └── amic_cli/    # escript: suggest, explain, generate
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

# Build a synthetic fixture (Phase 0 has no crawler yet)
./amic_cli generate --out /tmp/graph.json --actors 50 --seed 42

# Rank subscription suggestions for one actor
./amic_cli suggest --graph /tmp/graph.json --user actor1 --limit 10

# Inspect why two actors are connected
./amic_cli explain --graph /tmp/graph.json --from actor1 --to actor7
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

## Tests

```bash
mix test
```

59 tests covering graph construction, edge accumulation and reweighting, walk
convergence and determinism, opt-out and language filtering, feature computation,
synthetic fixture round-tripping, and CLI argument handling.
