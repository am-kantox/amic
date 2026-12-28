# Amic

> *amic* is Catalan for "friend". In the Fediverse, friendship is subscription.

Amic monitors one or more ActivityPub instances, builds a graph of people connected by
subscriptions, shared subject matter, and conversations, and answers:

> **"Who should this person subscribe to next, and why?"**

See [`docs/PLAN.md`](docs/PLAN.md) for the full design and phase breakdown.

## Production deployment

Production is **https://amic.oeditus.com**, on the existing `oeditus.com`
Ubuntu 24.04 x86_64 host. nginx terminates HTTPS and proxies to
`127.0.0.1:4000`. Amic runs as the separate `amic` system user, with its own
`amic_prod` PostgreSQL database. Other sites and their databases are independent.

### DNS and one-time provisioning

In the existing Route 53 **public hosted zone** for `oeditus.com`, create an
`A` record for `amic.oeditus.com` pointing to `44.252.183.238`, TTL 300.
Use a stable/Elastic IP for the host; no IPv6 record is needed without working
IPv6 routing. Do not create another hosted zone for this subdomain.

Upload `ops/` and `systemd/` to an administrator-owned directory on the host,
preserving their relative layout, then run `sudo sh ops/scripts/provision-host.sh`
there. The host needs PostgreSQL, nginx, Certbot, Python 3, OpenSSL, curl, tar,
and `flock` (util-linux). The script creates:

- A non-login `amic` runtime account and restricted `amic` database role.
- `/opt/amic/releases` and `/opt/amic/incoming`, writable by the existing
  `oeditus` deployment account.
- `/etc/amic/env` and `/etc/amic/actor.pem`, readable only by root and the
  runtime group. Passwords and the 3072-bit RSA key are generated on the host,
  never in GitHub Actions.
- `amic.service`, with migrations before startup, bounded BEAM schedulers,
  disabled Erlang distribution, loopback-only HTTP, and private-network/EC2
  metadata egress restrictions. Local PostgreSQL and DNS remain reachable.
- Permission for `oeditus` to restart or stop **Amic**, in addition to its
  pre-existing Yoke Cloud restart permission; no new general sudo permission.
- A daily `amic-backup.timer`, described below.

Provisioning does not start the application or configure nginx. It refuses to
overwrite an existing database identity and preserves existing runtime secrets.
If a configured deployment loses its signing key, restore the key from backup;
reprovisioning deliberately does not silently generate a replacement.

### nginx and certificates

Install `ops/nginx/amic-http.conf` as
`/etc/nginx/sites-available/amic.conf`, enable it with a symlink under
`sites-enabled`, and create `/var/www/letsencrypt`. This bootstrap virtual host
serves ACME challenges and returns 503 elsewhere. Verify `sudo nginx -t` before
reloading nginx. Do not replace the existing Oeditus virtual host.

Once public DNS resolves, issue the dedicated certificate:

```sh
sudo certbot certonly --webroot -w /var/www/letsencrypt \
  -d amic.oeditus.com --cert-name amic.oeditus.com \
  --deploy-hook "/usr/sbin/nginx -t && /usr/bin/systemctl reload nginx"
```

Then replace only the Amic virtual-host file with `ops/nginx/amic.conf`, test,
and reload nginx. `certbot.timer` renews the certificate; validate with
`sudo certbot renew --cert-name amic.oeditus.com --dry-run --run-deploy-hooks`.
The proxy preserves signed paths, query strings, Host, Date, Digest, and
Signature headers and does not cache API responses.

### Persistent federation identity

`AMIC_ACTOR_ID=https://amic.oeditus.com/actor` and
`AMIC_PRIVATE_KEY_PATH=/etc/amic/actor.pem` are set in `/etc/amic/env`.
Production refuses missing credentials, invalid actor URLs, and unreadable or
invalid RSA keys. The public key is derived from that private key at startup
and advertised at `/actor` as
`https://amic.oeditus.com/actor#main-key`.

Background crawls and actor/key fetches automatically sign with the deployment
identity, as do inbox deliveries. Explicit client signing options remain
available; `private_key: nil` deliberately makes an unsigned GET. A missing
configured key fails rather than falling back to unsigned traffic.

Keep the signing key outside releases and retain it across every redeployment.
The public identity is also discoverable as `acct:amic@amic.oeditus.com`.
Its actor document includes both `Service` and `amic:Aggregator`: Mastodon
rejects a custom actor type alone before attempting signature verification.
Public HTTPS and key discovery are prerequisites for strict Mastodon servers,
not a guarantee of access: instance policy, robots rules, and budgets still
apply.

### Continuous deployment

`.github/workflows/deploy.yml` runs after a successful **push** CI run on
`main`. It deploys only the current `main` SHA, and checks that the latest push
CI run for that exact SHA succeeded. PR code and superseded commits cannot be
deployed. Manual dispatch has the same CI/revision requirements.

The `production` GitHub environment permits only `main` and contains:

- `DEPLOY_SSH_HOST`: `oeditus.com`
- `DEPLOY_SSH_USER`: `oeditus`
- `DEPLOY_SSH_PRIVATE_KEY`: dedicated deployment identity
- `DEPLOY_SSH_KNOWN_HOSTS`: pinned host key obtained over trusted administrator SSH

The operator's identity files are `~/.ssh/amic-github-actions` and
`~/.ssh/amic-github-actions.known_hosts`. The public key is installed with SSH
`restrict` (no PTY/forwarding). This is still the existing shared deployment
account, not a forced-command/app-isolated SSH account. Runtime files are not
directly readable by it. Upload secrets with `gh secret set --repo
am-kantox/amic --env production NAME` through protected stdin, never inline.

CI builds on Ubuntu 24.04 with OTP 29 / Elixir 1.20 and runs the production
release smoke test against PostgreSQL 16, matching the host's database major.
The optional Rust NIF is not built for production; the pure-Elixir engine is
used.

Each deployment uploads an immutable release directory identified by the
tested SHA, run ID, and attempt. `ops/scripts/deploy-release.sh` takes a
host-side lock, atomically switches `/opt/amic/current`, restarts systemd,
and waits for database readiness at `/ready`. Startup/readiness failures
restore the previous code release. A failed first deployment is stopped for
operator diagnosis. Five recent releases plus the rollback target are retained.
**Database migrations are not rolled back:** keep them backward-compatible
and back up before destructive changes.

The initial production release was installed manually from a locally tested
Ubuntu 24.04 build. The CI-gated deployment workflow subsequently completed
successfully. New source changes must still be committed and pushed before
automatic deployment can include them.

### Operations, backups, and rollback

```sh
sudo systemctl status amic --no-pager
sudo journalctl -u amic -n 100 --no-pager
curl --fail https://amic.oeditus.com/health
curl --fail https://amic.oeditus.com/ready
curl --fail https://amic.oeditus.com/actor
sudo systemctl start amic-backup.service
sudo systemctl list-timers amic-backup.timer --no-pager
```

`/health` reports HTTP liveness; `/ready` also queries PostgreSQL.
`amic-backup.timer` runs daily at approximately 04:30 UTC. Root-only
`/var/backups/amic/<UTC timestamp>/` directories contain a custom-format
database dump, the protected runtime configuration/signing key archive, and
the current release path. Backups are written to a temporary directory before
being published. Local-only installations prune copies older than 30 days.
With S3 replication configured, only successfully replicated local copies
are eligible for pruning; pending copies are preserved even after 30 days.
**These backups contain secrets.** Encrypted off-host replication is described
below; local copies alone do not protect against loss of the server.

### Encrypted S3 replication

The infrastructure template is `ops/aws/amic-backups.yaml`. In the AWS
CloudFormation console, select **us-west-2**, upload this template, name the
stack `amic-backups`, retain `InstanceRoleName=certbot-dns-route53`, and
acknowledge the named IAM capability. An administrator must create the stack;
the instance's existing role deliberately cannot administer IAM.

The stack creates `amic-backups-077464847320-us-west-2`, blocks public access,
requires TLS, enables default S3 encryption and versioning, and expires current
backup objects after 90 days. Noncurrent versions expire after seven days and
incomplete multipart uploads after one day. Deleting the stack **retains the
bucket**. This is lifecycle retention, not immutable Object Lock protection.
The role gets an additional policy permitting only upload and multipart-abort
under `amic/`; existing Certbot/Route 53 permissions are unchanged. It receives
no backup read, list, or deletion rights.

Before upload, each completed backup is packaged and encrypted with age. Only
the public recipient is installed on production; S3 never receives plaintext.
The recovery identity is retained on the operator workstation at
`/home/am/.config/amic-backup/identity.txt` (mode 0600). **Back up this file in a
separate protected location, such as a password manager or encrypted offline
storage. Losing it makes the off-host backups unrecoverable.** Do not commit it,
copy it to production, or print its contents. Retain historical identities
until all backups encrypted to them have expired.

The host additionally requires `age` and `python3-boto3`. The root-only
`/etc/amic-backup/config.json` follows `ops/aws/backup-config.example.json`, and
`/etc/amic-backup/recipients.txt` holds the public recipient. No static AWS
keys are stored: the uploader requires the EC2 IAM credential provider and
checks the expected bucket-owner account on uploads. The Amic runtime account
cannot read this configuration and cannot access EC2 metadata.

After the stack reports `CREATE_COMPLETE`, activate replication on the host:

```sh
sudo /usr/local/sbin/amic-backup-enable
```

This performs the initial catch-up upload **before** creating the
`/etc/amic-backup/enabled` marker. A missing bucket or denied upload leaves
replication unactivated and local backups intact. Without the marker, daily
local backups continue and log that off-host activation is pending.

Once activated, the existing daily backup service also encrypts and uploads
pending backups. Upload errors fail the systemd run; monitor
`journalctl -u amic-backup` and `systemctl --failed` or connect these to the
operator's alerting system. A root-only `replicated.json` receipt records the
ciphertext SHA-256 and destination only after the S3 transfer succeeds.
Re-running `sudo /usr/local/sbin/amic-backup-replicate` catches up without
reuploading matching receipts. Changed destinations/recipients require new
uploads. Failed uploads are retried by the next run without deleting pending
local copies; monitor disk space if replication remains broken.

Objects are named `amic/<UTC backup timestamp>/backup.tar.age`. To verify an
actual recovery copy, download one through an administrator-authorized S3
console/session on the operator workstation; the server's upload-only role
cannot download it. Then run:

```sh
python3 ops/scripts/verify-backup.py /path/to/downloaded/backup.tar.age \
  --identity /home/am/.config/amic-backup/identity.txt
```

Optionally pass `--sha256` from the receipt or S3 object metadata. Verification
decrypts into a protected temporary directory, validates the PostgreSQL archive,
checks that runtime configuration and the federation key are present, then
removes temporary plaintext. It does not restore over a running database or
display secrets. This archive-validation check is not a substitute for periodic
full database restores on a disposable recovery host.

Production installation and the local encryption/recovery check do not by
themselves prove an S3 upload. Confirm activation, upload receipts and a
downloaded-object recovery check after the administrator creates the stack.

To roll code back manually, atomically repoint `/opt/amic/current` to a known
retained release, restart `amic`, and check `/ready`. Do not run an old release
against an incompatible newer database schema. Full recovery requires stopping
Amic, restoring the database with `pg_restore` as its owner, and restoring the
matching `/etc/amic` files with root ownership, `amic` group, directory mode
0750 and file mode 0640 before restarting. Never restore over other databases.

The nginx configuration before initial setup was saved under
`/var/backups/amic-bootstrap-20261215/`. Release code is stored separately in
`/opt/amic/releases`; keep repository history and workflow artifacts available
for rebuilding it.

Validate deployment tooling with `shellcheck ops/scripts/*.sh
rel/overlays/bin/server rel/overlays/bin/migrate` and
`python3 -m unittest discover -s test -p '*_test.py' -v`. To smoke-test a built
release, provide an **empty disposable** database through `AMIC_DB_*` and run
`sh ops/scripts/smoke-release.sh`; never point this test at production.

---

## Status

| Phase | Scope | State |
|---|---|---|
| **0 — Skeleton** | Graph, ranking engine, scoring, synthetic fixtures, CLI | ✅ **Complete** |
| **1 — Real ingest** | HTTP Signatures, depth-2 crawl, Postgres | ✅ **Complete** |
| **2 — Semantic** | Language ID, LSA topic vectors, topic edges | ✅ **Complete** |
| **3 — Specification** | FEP-7e9f, explicit request model, LLM plug | ✅ **Complete** |
| **4 — HTTP API** | Spec endpoints, opt-out registry | ✅ **Complete** |
| **5 — AP inbox** | Signature verification, inbox delivery, opt-out authorisation | ✅ **Complete** |
| **6 — Politeness** | robots.txt, persistent cross-run budgets | ✅ **Complete** |
| **7 — Profiling** | Adjacency indexes, mass pruning | ✅ **Complete** |
| **8 — Rust NIF** | Walk implemented in Rust; measured and **not** enabled by default | ✅ **Complete** |
| **9 — Observability** | Budget visibility, CI benchmarks | ✅ **Complete** |
| **10 — Bridges** | Betweenness centrality, echo-chamber-breaking suggestions | ✅ **Complete** |
| **11 — Live crawl** | First real crawl; found and fixed a politeness bug | ✅ **Complete** |
| **12 — Resumable crawls** | Persisted deferred URLs, exponential backoff | ✅ **Complete** |
| **13 — Reciprocity** | Accounts that follow you but you do not follow back | ✅ **Complete** |
| **14 — Why not** | Explain why an account was excluded | ✅ **Complete** |
| **15 — Path search** | Weighted shortest path between two actors | ✅ **Complete** |
| **16 — Public graph + GUI** | Hourly-limited graph endpoint, web interface | ✅ **Complete** |
| 17 — Rust graph store | Build once in Rust, query many times | Postponed |
| **18 — Local Fediverse node** | Invite-code & admin-approved registration, per-user AP actors, history/bookmarks, `/admin` panel | ✅ **Complete** |

---

## Layout

```
amic/
├── apps/
│   ├── amic_core/         # pure domain: graph, ranking, scoring, request/suggestion
│   ├── amic_nlp/          # language ID, topic vectors, profiles, LLM adapters
│   ├── amic_activitypub/  # AP client + HTTP Signatures
│   ├── amic_store/        # Ecto schemas, Postgres, graph loader, opt-out registry
│   ├── amic_crawl/        # frontier, rate limiter, crawler, Oban workers
│   ├── amic_api/          # Plug router serving FEP-7e9f over HTTP
│   └── amic_cli/          # escript
├── docs/
│   ├── PLAN.md
│   └── fep/               # FEP-7e9f specification + JSON-LD context
└── scripts/               # manual probes, demos, spec validation
```

`amic_core` has no Ecto and no HTTP. It takes a graph snapshot and returns ranked
suggestions, which keeps it property-testable and lets the ranking engine be swapped
for a Rust NIF later without touching anything else.

---

## The specification (FEP-7e9f)

`docs/fep/fep-7e9f.md` — *Federated subscription suggestions*. Written as a
[Fediverse Enhancement Proposal](https://codeberg.org/fediverse/fep) so third
parties can implement it independently.

It defines:

| Term | Purpose |
|---|---|
| `amic:Aggregator` | An actor other instances can address for suggestions |
| `amic:SuggestionRequest` | Person of interest + languages + subjects |
| `amic:SuggestionCollection` | Ranked suggestions with confidence and reasons |
| `amic:OptOut` | Exclude an actor from all suggestions |

**Combination rule: AND across criteria, OR within a criterion.**

```
(L = ∅ ∨ langs(a) ∩ L ≠ ∅) ∧ (S = ∅ ∨ subjects(a) ∩ S ≠ ∅)
```

An empty criterion is vacuously satisfied — never "match nothing". An actor with
no subject profile satisfies the subject criterion, because absence of a profile
is missing evidence rather than negative evidence.

`scripts/check_spec.exs` extracts every JSON example from the spec and validates
it, including the structural invariants stated in prose. A spec whose examples
do not parse is worse than no spec, because implementers copy the examples.

```bash
mix run --no-start scripts/check_spec.exs
# 7/7 examples valid.
```

### Request model (`AmicCore.Request`)

A validating struct, so the rest of Amic never re-checks that `languages` is a
list of valid BCP 47 tags. Invalid tags are **dropped, not rejected** — a client
sending one bad tag should still get suggestions.

```elixir
{:ok, req} = AmicCore.Request.new(
  person_of_interest: "https://mastodon.example/users/alice",
  languages: ["ca", "en"],
  subjects: ["rust"]
)

{:ok, candidates} = AmicCore.Rank.Walk.rank_request(graph, req)
ranked = AmicCore.Score.rerank(graph, req.person_of_interest, candidates,
                               subjects: req.subjects)
coll = AmicCore.Suggestion.new(req.person_of_interest, ranked)
```

`AmicCore.Suggestion` enforces the spec's invariants: sorted by confidence,
`totalItems` matches, confidence in `0.0..1.0`, non-empty reasons, and at most
three suggestions per instance.

### LLM plug (`AmicNlp.Llm`)

A behaviour with **three adapters**:

| Adapter | Purpose |
|---|---|
| `AmicNlp.Llm.Null` | Default. No LLM. Amic is fully functional with it. |
| `AmicNlp.Llm.OpenAi` | Any OpenAI-compatible endpoint — OpenAI, Azure, Ollama, llama.cpp, vLLM |
| *(your own)* | Implement the behaviour |

```elixir
# config/config.exs
config :amic_nlp, :llm, AmicNlp.Llm.OpenAi
config :amic_nlp, AmicNlp.Llm.OpenAi,
  base_url: "http://localhost:11434/v1",
  api_key: "ollama",
  model: "llama3.2"
```

Every callback returns `{:ok, _}` or `{:error, _}` and never raises. The
convenience wrappers degrade rather than fail:

| Call | No LLM configured |
|---|---|
| `Llm.group_subjects/2` | single `"all"` bucket |
| `Llm.summarise_group/2` | `{:ok, nil}` |
| `Llm.analyse_profile/2` | `{:ok, []}` |

**The LLM is used only for grouping and analysis, never ranking.** An LLM in the
ranking path would make results non-reproducible, which the ranking engine's
determinism contract forbids.

`AmicNlp.Subjects` groups known terms locally by lexicon and only hands the
unknown remainder to the LLM — so the common case costs no tokens.

---

## The HTTP API (`amic_api`)

Serves the spec over plain HTTP. Start it with `mix run --no-halt` (port 4000 by
default, `AMIC_PORT` to override).

| Endpoint | Purpose |
|---|---|
| `GET /health`, `GET /ready` | Liveness and PostgreSQL readiness probes |
| `GET /swagger`, `GET /docs/swagger` | Self-contained interactive OpenAPI 3.0.3 Swagger explorer ("Try it out", schema browser, `curl` generator) |
| `GET /openapi.json` | Machine-readable OpenAPI 3.0.3 specification (`Access-Control-Allow-Origin: *`; static copy in `docs/openapi.json`) |
| `GET /actor` | The `amic:Aggregator` document (with FEP-844e `generator.implements` capabilities) |
| `GET /.well-known/webfinger` | WebFinger discovery (`acct:amic@<host>` and active local users `acct:<username>@<host>`) |
| `GET /.well-known/nodeinfo`, `GET /nodeinfo/2.1` | NodeInfo 2.1 (FEP-f1d5) server metadata, usage counts, supported FEPs, and OpenAPI/Swagger links |
| `GET /actor/outbox`, `GET /actor/followers` | Aggregator ActivityPub collections |
| `POST /inbox`, `POST /actor/inbox` | Signed ActivityPub inbox (`Create(SuggestionRequest)`, `Create(OptOut)`, `Follow`, `Undo`) |
| `POST /v1/suggestions` | Body: `amic:SuggestionRequest` → `amic:SuggestionCollection` (unsigned allowed for `discoverable: true`; HTTP Signature required for `discoverable: false`) |
| `POST /v1/optout` | **Signed** body: `{"actor": "<ap_id>"}` → `202 Accepted` |
| `GET /v1/optout/:ap_id` | Whether an actor has opted out |

### OpenAPI 3.0.3 & Swagger UI for third-party clients

Amic exposes its complete HTTP and ActivityPub surface as a dynamic OpenAPI 3.0.3
document (`GET /openapi.json`, with `servers[0].url` set to the running node's
public origin and CORS enabled) and a zero-CDN interactive Swagger explorer at
`GET /swagger` (and `GET /docs/swagger`). A static snapshot is also committed at
`docs/openapi.json` for offline SDK generation (`openapi-generator`, Postman,
Insomnia, Bruno, or Swagger Editor).

The specification documents all 10 endpoint groups (Health & Discovery,
Suggestions & Search, Neighbourhood Graph, Opt-Out & Privacy, Crawl &
Politeness, Federation & Peer Summary, Authentication & Accounts, Personal
History & Curation, Per-User ActivityPub, and Admin), including all three
authentication schemes (`HttpSignature`, `SessionCookie`, and `CsrfToken`),
rate-limiting headers, caching semantics, auto-crawl `202` responses, and error
codes.

```bash
curl -X POST http://localhost:4000/v1/suggestions \
  -H 'content-type: application/json' \
  -d '{"type":"amic:SuggestionRequest",
       "personOfInterest":"https://a.example/alice",
       "languages":["ca"]}'
```

```json
{
  "type": "amic:SuggestionCollection",
  "personOfInterest": "https://a.example/alice",
  "attributedTo": "https://amic.example/actor",
  "totalItems": 1,
  "orderedItems": [
    {
      "type": "amic:Suggestion",
      "suggestion": "https://b.example/bob",
      "confidence": 0.0,
      "reason": ["connected through people you follow"]
    }
  ]
}
```

**Why plain HTTP as well as ActivityPub.** The FEP defines inbox delivery as the
REQUIRED path; this is the OPTIONAL `amic:queryEndpoint` the spec allows an
aggregator to advertise. Most clients that would consume suggestions are web
apps, not ActivityPub servers, and requiring them to implement HTTP Signatures
and inbox delivery to read a list of names is a barrier with no security
benefit — the data is public.

### Opt-out registry (`AmicStore.OptOut`)

A first-class table, not a flag on `actors`, because:

- an actor may opt out before we have ever crawled them, so there may be no
  `actors` row to flag;
- the registry must survive a re-crawl that rewrites the actor row;
- "was this actor crawled?" and "may we suggest this actor?" are different
  questions.

`GraphLoader` marks opted-out actors from the registry when building the graph,
so `Graph.suggestable?/2` remains the single place exclusion is enforced at query
time. Verified end to end: opting out `bob` over HTTP removes him from the next
suggestion response immediately.

---

## The ActivityPub inbox (`POST /inbox`)

The spec's **REQUIRED** delivery path. The HTTP API above is the OPTIONAL query
endpoint; this is how a conforming ActivityPub client actually talks to an
aggregator.

| Activity | Effect |
|---|---|
| `Create` + `amic:SuggestionRequest` | Delivers an `amic:SuggestionCollection` to the sender's inbox |
| `Create` + `amic:OptOut` | Records the opt-out |
| `Follow` / `Undo(Follow)` | Accepted, so the aggregator appears in followers collections |

### Verification is two separate steps

`AmicApi.Plugs.VerifySignature` does only the **cryptographic** half: it proves
*who signed*, and puts the verified `keyId` and owning actor into `conn.assigns`.
`AmicApi.Inbox` does the **authorisational** half: what that actor may do.

Conflating the two is the classic mistake — a valid signature from actor A
proves A signed it, not that A may act on behalf of B.

### The anti-spoofing rule

An `amic:OptOut` is accepted **only** when the signing actor is the actor named
in the object:

```elixir
target != signer -> {:error, :optout_actor_mismatch}
```

Without this, anyone could remove anyone else from recommendations. A refused
attempt is logged.

A `amic:SuggestionRequest` for a third party is refused unless that person is
`discoverable: true`, because differencing results reveals their subscriptions.

### Digest validation

A signature covers the *digest header*, not the body. Without a separate check,
an attacker could replay a valid signature with a different body and the
signature would still verify. `verify_digest/2` cross-checks the header against
the actual body and returns `digest_mismatch` — a more precise error than
`invalid_signature`.

### `/v1/optout` requires a signature

The plain HTTP opt-out endpoint is signed too, using the same plug. Without it,
anyone could opt out anyone — the HTTP surface had no way to prove who was
asking. The signer must be the actor being opted out, exactly as on the inbox
path.

```
$ curl -X POST localhost:4000/v1/optout -d '{"actor":"https://a.example/alice"}'
401 {"error":"missing_signature","message":"This endpoint requires an HTTP Signature."}
```

### Replay protection

A captured signed request stays valid forever unless the timestamp is checked:
the signature covers the `Date` header, but nothing forces that header to be
recent. Requests whose `Date` is more than `:date_window_seconds` (default 300)
from now are rejected as `date_out_of_range`. The window is symmetric because
clock skew between instances is real. A missing `Date` is `missing_date`; an
unparseable one is `invalid_date`.

### Key caching

`AmicApi.KeyCache` caches public keys in ETS with a TTL (default 300s). Without
it, every inbound signed request would fetch a remote actor document — hammering
instances that never asked to be crawled.

**Failures are deliberately not cached.** Caching "this key does not exist" would
let an attacker poison the cache by racing a fetch before the legitimate key is
published. A transient network blip therefore costs one retry, not a pinned bad
answer.

### Verified end to end over real HTTP

```
1. unsigned         -> 401 missing_signature
2. signed Follow    -> 202 accepted
3. signed opt-out   -> 202 accepted   (registry confirms true)
4. spoofed opt-out  -> 403 optout_actor_mismatch
```

and for `/v1/optout` specifically:

```
1. unsigned         -> 401 missing_signature
2. signed by self   -> 202 accepted
3. signed for other -> 403 optout_actor_mismatch
4. stale Date       -> 401 date_out_of_range
```

`scripts/inbox_e2e.exs` and `scripts/optout_e2e.exs` reproduce these. They need
the server running with an injectable key fetcher, since `keyId` cannot be
resolved over DNS in a dev environment — the same seam production uses for
caching.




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

### Profiling: what the walk actually costs

The plan gated the Rust accelerator on profiling. Profiling found three problems:

**1. Neighbour lookups were O(E), not O(degree).** `out_edges/2` scanned every
edge in the graph, and the walk calls it once per node per iteration — making
each iteration O(V·E). Fixed with `out_index` / `in_index` maintained alongside
the edge map.

**2. Redundant per-node sorting.** `propagate/4` sorted each node's edges every
iteration. The index order is already stable, so the sort bought no determinism.
Removed.

**3. The walk touches the whole reachable graph.** A personalised walk spreads
probability everywhere, so cost scales with graph size. Added relative mass
pruning (`:walk_prune_ratio`, default `1.0e-3`).

Measured on a 5000-actor, 15k-edge graph:

| Ratio | Time | Top-20 overlap with exact |
|---|---|---|
| 0.0 (exact) | 307 ms | 20/20 |
| 1.0e-3 | 27 ms | 18/20 |
| 1.0e-2 | 1.8 ms | 14/20 |

The default trades a tail-only disturbance for an 11× speedup. `WalkPerformanceTest`
pins that trade-off so changing it is deliberate.

**The Rust accelerator is now justified** — the walk is still the dominant cost
and still scales with graph size, which is the batch/CPU-bound shape the plan
said would warrant a NIF.

---

## The Rust NIF: built, measured, and deliberately not enabled

`native/amic_walk` implements the walk in Rust behind `AmicCore.Rank.Nif`, with
`AmicCore.Rank.Auto` selecting between engines.

```bash
mix amic.build_nif     # builds the crate and copies it into priv/
```

**It is correct.** `AutoTest` asserts the Rust and Elixir engines produce
identical rankings, including domain filtering (opt-out, language, subjects).

**It is not enabled by default, because it is slower.** The NIF computes the
walk in **3.6 ms** where Elixir takes ~80 ms on a 20k-actor graph — a 20× win on
the algorithm. But the graph has to cross the BEAM/NIF boundary on every call,
and building 60k tuples in Elixir costs **~300 ms**:

| Actors | Elixir | NIF | Winner |
|---|---|---|---|
| 1,000 | 18.6 ms | 1.1 ms | **NIF, 16×** |
| 5,000 | 14.8 ms | 9.8 ms | NIF, 1.5× |
| 10,000 | 36.5 ms | 38.5 ms | Elixir |
| 20,000 | 23.6 ms | 77.9 ms | **Elixir, 3×** |

The boundary dominates above ~2000 actors, so `:auto` stays on Elixir. Setting
`:engine, :nif` forces the NIF and fails loudly if the library is missing.

**What would actually work** is a Rust-*owned* graph store: build the CSR once,
query it many times, never convert per call. That is a different architecture,
not a drop-in accelerator, and is the natural next step if scale demands it.
The NIF is kept because it is correct, tested, and is the foundation for that.

This is the plan's own gate working as intended: profiling justified trying
Rust, and measurement showed the specific shape Rust would have to take.

---

## Observability

Two gaps closed, both prompted by the same lesson: correctness tests do not
catch performance regressions, and a system you cannot inspect is one you cannot
operate.

### Budget visibility

`AmicStore.CrawlBudget` gained `status/2`, `report/1` and `summary/1`:

```bash
$ ./amic_cli budget
host                            used      limit
fosstodon.org                   500       500 EXHAUSTED
mastodon.social                 42        500

$ ./amic_cli budget --host mastodon.social
mastodon.social
  used:      42
  limit:     500
  remaining: 458
```

Also over HTTP, read-only and unauthenticated — it reveals nothing about users,
only about our own politeness, and an operator auditing that should not need a
key:

```
GET /v1/budgets          -> {"day": "...", "hosts": [...]}
GET /v1/budgets/:host    -> {"host": ..., "used": ..., "remaining": ..., "exhausted": ...}
```

`amic_cli budget --reset HOST` clears a host's allowance for operator
intervention.

### CI benchmarks

`mix amic.bench` runs four scenarios and **exits non-zero** when any exceeds its
budget, so a tenfold slowdown fails the build:

```
scenario    actors   edges    walk ms   rerank ms   total ms  budget
small       100      296      1.3       0.8         2.1       50 ok
medium      1000     2996     11.4      0.4         11.8      100 ok
large       5000     14996    19.3      0.9         20.2      300 ok
xlarge      20000    59996    8.8        0.6         9.5       1500 ok
```

Note `xlarge` is *faster* than `large` — pruning bites harder on bigger graphs,
which is the intended behaviour.

The small and medium scenarios also run under `mix test`, so the ordinary suite
catches regressions. Budgets are deliberately loose: they catch order-of-magnitude
problems, not noise on a slower runner.

`.github/workflows/ci.yml` runs format check, compile with warnings-as-errors,
the full test suite, the FEP example validation, and the benchmarks — plus a
separate job that tests, formats and lints both Rust crates.

### Rust testability

The Rust code is split into two crates:

| Crate | Purpose |
|---|---|
| `native/amic_walk_core` | The algorithm. Plain rlib, no NIF dependency, **15 unit tests** |
| `native/amic_walk` | The NIF boundary only |

The split is not cosmetic: Rustler resolves `enif_*` symbols from the BEAM at
load time, so a test binary that links the NIF entry points cannot run
standalone. Putting the algorithm in a dependency-free crate makes it testable
with a plain `cargo test` — including a test asserting the Rust numbers match
the Elixir implementation exactly.

---

## Bridges: echo-chamber breaking

Ordinary recommendation optimises for similarity — more of what you already
follow. That is useful, and it is also how a feed becomes a bubble. A **bridge**
is the opposite: someone who spans communities you are not in, and whose value
is precisely that they are *not* like your current follows.

### The signal

A candidate is a bridge when it has **high betweenness centrality** and **low
overlap** with the seed's subscriptions. Both halves matter: high betweenness
alone surfaces popular hubs, low overlap alone surfaces strangers.

`AmicCore.Graph.Betweenness` implements Brandes' algorithm over the undirected
projection. Exact betweenness is O(V·E), so sources are sampled by a fixed
stride — deterministic, and accurate enough to rank candidates.

### Why it is a separate mode

`AmicCore.Score` deliberately rewards similarity. Bridges are the inverse
objective, so they are a separate endpoint and CLI verb rather than another
weight in the same sum — mixing them would weaken both.

```bash
./amic_cli generate --out /tmp/g.json --actors 40 --communities
./amic_cli bridges --graph /tmp/g.json --user a1 --limit 3
```

```
Bridges for a1 (accounts spanning communities you are not in):

  1. b1  (score 1.0)
       - connects otherwise separate parts of the network
       - you share almost no subscriptions with them
  2. connector  (score 0.9459)
       - connects otherwise separate parts of the network
       - you share almost no subscriptions with them
```

```
POST /v1/bridges    body: amic:SuggestionRequest -> amic:SuggestionCollection
```

### A fixture that actually has bridges

`AmicCore.Synthetic.build/1` produces a densely interconnected graph where the
seed follows 46 of 60 actors — fine for ranking mechanics, but it has no
*communities*, so it has no bridges. `AmicCore.Synthetic.Communities` produces
two rings joined by one connector, which is the shape the feature exists for.
`--communities` selects it.

---

## The first live crawl

`scripts/live_crawl.exs` crawls a real instance (fosstodon.org, depth 1, 15
actors). Every crawler test until now used fakes, so this was the first time the
politeness machinery met real servers.

```
1. robots.txt
   allowed: true   crawl_delay: nil
2. crawl (depth 1, max 15 actors)
   stopped:   exhausted
   actors:    7
   follows:   12
   blocked:   1 (robots.txt)
   deferred:  0
   elapsed:   5.2s
3. persisted state
   actors in db:  13
   follows in db: 12
   budget used:   2
```

**What it proved:** signing works against a real instance, follows persist, the
daily budget is consumed, and a suggestion can be produced from real data.

**What it found:** real instances return `503`, `401` and empty bodies. The
crawler survived all three — but Req was **retrying 503s**, hammering servers
that were already struggling. That is precisely the behaviour Amic exists to
avoid, and no fake had ever simulated it.

Fixed by setting `retry: false` on the HTTP client: retry policy belongs to Oban
(durable, backed off, resumable), not to the HTTP layer. The same crawl went
from **22.5s to 5.2s**, since the retries were pure waste.

Also confirmed live: `robots.txt` blocked `social.remotelab.uk`, which the
crawler correctly skipped rather than aborting.

### The second bug: one busy host stopped the whole crawl

A larger run (`scripts/live_crawl_large.exs`, 300 actors, depth 2) exposed a
worse problem. The crawl stopped at `rate_limited` after 12 actors — because
**any single throttled host ended the entire run**. With 34 hosts in play, the
first busy one killed the crawl, so depth 2 was never reached.

That is wrong twice over: a busy host says nothing about the other 33, and
stopping on the first throttle means never getting past the first ring.

Fixed by deferring the URL and continuing, rather than returning from the walk.
`:rate_limited` and `:budget_exhausted` are no longer stop reasons; the crawl
finishes and reports what it deferred.

| | Before | After |
|---|---|---|
| stopped | `rate_limited` (aborted) | `exhausted` (completed) |
| actors crawled | 12 | **22** |
| blocked by robots | 1 | **6** |
| deferred | 1 | 4 |

The Oban worker now keys its snooze on a non-empty `deferred` list rather than
on the stop reason, since a non-empty list is the real "come back later" signal.

**Both bugs were invisible to the test suite.** They needed many hosts and real
throttling to appear — which is the argument for live testing that fakes cannot
replace.

---

## Resumable crawls

A crawl defers a URL when its host is rate limited or over budget. Before this,
that work was simply **lost**: the crawl reported what it skipped and then
forgot it, so a large crawl never finished — it repeatedly reached the same wall
and reported the same deferrals.

`AmicStore.DeferredQueue` closes the loop. Deferred URLs survive the process, so
an Oban worker that snoozes and restarts finds the work still waiting.

| Behaviour | Detail |
|---|---|
| Uniqueness | `(url, seed)` — the same URL can be deferred by two crawl roots |
| Backoff | 60s, 120s, 240s … capped at a day |
| Resume | A crawl seeds its frontier from `due_urls/2` before walking |
| Resolution | A successful fetch removes the URL from the queue |

```elixir
# Persisted automatically; opt out per crawl:
Crawler.crawl(seed, persist_deferred: false, resume: false)
```

Verified live: a 300-actor depth-2 crawl deferred 4 URLs, and all 4 were
persisted and waiting for the next run.

### A bug this exposed

`function_exported?/3` returns `false` for a module that has not been loaded
yet, so the first version silently disabled persistence — the crawl recorded
deferrals in memory and wrote nothing. Caught by the round-trip test; fixed with
`Code.ensure_loaded?/1` first. Worth noting because it fails *silently*: no
error, no warning, just a feature that does nothing.

---

## Reciprocity: they already follow you

The cheapest and highest-conversion suggestion type there is. The person has
already subscribed to you, so the only question is whether you noticed. No graph
walk, no topic model, no inference — the edge exists, it just points one way.

```bash
./amic_cli db-reciprocal --user https://a.example/seed
```

```
Reciprocal follows for https://a.example/seed (they follow you, you do not follow back):

  1. https://b.example/follower  (score 1.0)
       - follows you, but you do not follow back
```

```
POST /v1/reciprocal    body: amic:SuggestionRequest -> amic:SuggestionCollection
```

### Ordering

Every candidate has the base signal (they follow you). Beyond that:

1. **interaction** — replies, boosts, mentions. Stronger than a bare follow.
2. **shared subjects** — a mild tiebreaker so the list is not arbitrary.

### Why it is separate from the main ranking

`AmicCore.Score` weights mutual subscriptions highly, but a one-way inbound
follow is a *different* signal: not "you have things in common" but "they
already chose you". Mixing it into the same weighted sum would bury it under
weaker signals from accounts with no relationship at all.

Note that `AmicCore.Reciprocity` computes cosine locally rather than calling
`AmicNlp.Topic`: `amic_core` is the bottom of the dependency graph and must not
depend on the NLP layer.

---

## Why not: explaining exclusions

A recommender that only says "here are ten names" is impossible to debug and
hard to trust. When someone asks *"why isn't Bob in my suggestions?"*, the answer
is usually one of a handful of concrete reasons — and the ranking code already
knows it, then throws it away.

`AmicCore.Explain` recovers it.

```bash
$ ./amic_cli why-not --graph /tmp/g.json --user a1 --actor a2
For a1: not suggested (already_followed)
  You already follow a2.

$ ./amic_cli db-why-not --user https://a.example/seed --actor https://c.example/hidden
For https://a.example/seed: not suggested (not_discoverable)
  https://c.example/hidden is not marked discoverable.
```

```
GET /v1/why-not/:ap_id/:actor[?langs=ca,en]
```

```json
{
  "personOfInterest": "https://a.example/seed",
  "actor": "https://c.example/hidden",
  "suggested": false,
  "reason": "not_discoverable",
  "message": "https://c.example/hidden is not marked discoverable."
}
```

### The reasons

| Reason | Meaning |
|---|---|
| `self` | It is the person of interest |
| `excluded` | Explicitly excluded by the caller |
| `unknown_actor` | Not in the graph |
| `opted_out` | Opted out of Amic entirely |
| `not_discoverable` | `discoverable: false` |
| `inactive` | Appears dormant |
| `already_followed` | The seed already subscribes |
| `language_mismatch` | Posts in none of the requested languages |
| `subject_mismatch` | Profile misses every requested subject |
| `not_reachable` | No path from the seed |
| `below_cutoff` | Reachable, but outside the result limit |

Reasons are ordered from most fundamental to least: an actor who opted out is
not also reported as "language mismatched", even if both are true.

### Why it lives in `amic_core`

These are domain rules, not presentation. Keeping them next to `Graph` and `Walk`
means the explanation cannot drift from the behaviour it describes — the same
conditions decide and explain. `Graph.suggestable?/2` collapses three distinct
reasons into one boolean; `Explain` recovers which.

`not_reachable` and `below_cutoff` need the walk's results, so callers pass
`:candidates`. Without them the two are indistinguishable and everything reports
as `not_reachable` — an honest limitation rather than a guess.

---

## Path search: how are these two connected?

`amic explain alice bob` answers the debugging question directly, and it is
genuinely useful: when a suggestion appears, you often want to know *why*.

```bash
$ ./amic_cli explain --graph /tmp/g.json --from a1 --to b1
No direct edge a1 -> b1.

Shortest weighted path (2 hop(s)):
  a1 -> connector -> b1
    a1 -> connector  (1.0) [social 1.0]
    connector -> b1  (1.0) [social 1.0]
```

### Weighted, not just shortest

`AmicCore.Graph.Paths` runs Dijkstra over **inverted** weights, so a strong edge
costs little and a weak one costs a lot. The result is the path that best
*explains* the connection rather than merely the one with fewest hops: a 3-hop
route of strong follows beats a 2-hop route through weak semantic edges.

Edges are undirected by default — "how are these connected" is a structural
question, and a path running against the arrows is still a real connection.
`directed: true` respects direction when that matters.

The CLI prints both the direct edge (if any) and the path, because they answer
different questions: the edge says *what* the relationship is, the path says
*how it is reachable*.

---

## Public graphs and the web GUI

### `GET /v1/graph/:ap_id` — hourly limited

Returns a neighbourhood as flat `nodes`, `edges` and `suggestions`, ready for a
browser to render.

```
GET /v1/graph/https%3A%2F%2Fa.example%2Fseed?limit=10&langs=ca
```

**One request per actor per hour.** A second request inside the window is
rejected with `429` and a `retry-after` header:

```
HTTP/1.1 429 Too Many Requests
retry-after: 3598
{"error":"rate_limited","message":"This graph was requested recently. Try again in 1 hour."}
```

Rejected rather than queued: a caller who asks twice in a minute wants an answer
now, and "come back in 47 minutes" is more useful than silence.

The window is **fixed, not sliding** — a sliding window would let someone who
waits 59 minutes get two answers a minute apart, which defeats the purpose. A
rejected request does not extend the window, so hammering cannot lock a caller
out indefinitely.

Responses are cached for the same hour, with single-flight so two simultaneous
cold requests cost one load rather than two. Failures are never cached: a
transient database blip must not become an hour of failed requests.

`AmicApi.HourlyLimit` is separate from `AmicCrawl.RateLimiter` on purpose — the
latter protects *other people's servers*, this protects *our database*. Different
concern, different window.

### `GET /` — the web GUI

A single self-contained page: no build step, no bundler, no external assets.
Deploying Amic stays `mix run --no-halt`.

- Dark, high-contrast palette; system font stack so it renders natively everywhere
- Two-column split collapsing to one on narrow screens
- Form for actor id, suggestion count and language filter
- Renders suggestions with confidence bars and reasons
- **Treats `429` as a normal outcome**, not an error — it shows the wait time

Verified: all tags balanced, **zero external references**, 10KB total.

---

## Local Fediverse accounts, approvals, and per-user history

Amic can also act as a lightweight Fediverse node for locally registered users,
giving each approved account an ActivityPub `Person` identity (`@username@<host>`)
alongside private search/graph history and bookmarks.

### Registration & federated sign-in

- **Sign in with your existing Fediverse account** (`/login` → `POST /v1/auth/fediverse/start`
  & `GET /v1/auth/fediverse/callback`): enter any Mastodon-compatible instance or
  handle (e.g. `mastodon.social` or `@you@mastodon.social`). Amic dynamically
  registers an OAuth2 client once per instance (`read:accounts read:follows read:statuses`),
  verifies your identity via `/api/v1/accounts/verify_credentials`, marks your
  account for **live daily self-import** (storing the read-only token encrypted
  at rest with AES-256-GCM), and refreshes your follows and latest 100 public
  toots daily via Oban (`AmicApi.Worker.SyncSelfImport`, `30 3 * * *`). You can
  trigger an on-demand sync (`POST /v1/me/sync`) or disable live sync and wipe
  the stored token (`DELETE /v1/me/sync`) anytime from `/account`, and revoked
  tokens are automatically wiped on `401`/`403`.
- **Local account with a valid invite code** (`/register` or `POST /v1/auth/register`): the
  invite is consumed atomically and the account is activated immediately (`201 Created`).
- **Local account without an invite code**: the account is created in `pending` state (`202 Accepted`).
  It cannot sign in and is not exposed over WebFinger or ActivityPub until an
  instance admin approves it on the dedicated **`/admin`** page.

### Bootstrapping the first admin

Federated accounts listed in `AMIC_ADMIN_HANDLES` (comma-separated, defaulting
to `@mudasobwa@mastodon.social`) are automatically granted admin access upon
signing in via Fediverse OAuth. You can also create a local admin account:

```sh
# Development
mix amic.create_admin yourhandle "a-strong-password"

# Production release (on the host, as the amic user)
/opt/amic/current/bin/amic eval 'AmicStore.Release.create_admin("yourhandle", "a-strong-password")'
```

Once signed in at `/login`, visit `/admin` to approve or reject pending
registrations, suspend accounts, and create or revoke single-/multi-use invite
codes.

### Per-user ActivityPub endpoints & personal history

Every active local user gets their own RSA-2048 keypair (private key encrypted at
rest with AES-256-GCM using `AMIC_SECRET_KEY_BASE`, or derived from
`AMIC_PRIVATE_KEY_PATH` if unset) and full ActivityPub endpoints:

| Endpoint | Purpose |
|---|---|
| `GET /users/:username`, `GET /@:username` | ActivityPub `Person` JSON-LD (or HTML profile page for browsers) |
| `GET /.well-known/webfinger` | Resolves `acct:<username>@<host>` for active users |
| `POST /users/:username/inbox` | Signed inbound `Follow`, `Undo`, `Accept`, `Reject`, `Create`, etc. |
| `GET /users/:username/outbox`, `/followers`, `/following` | User ActivityPub `OrderedCollection`s |
| `GET /users/:username/statuses/:id` | Individual ActivityPub `Note` object |
| `GET /register`, `/login`, `/account`, `/admin` | Self-contained web UI pages |
| `POST /v1/auth/register`, `/v1/auth/login`, `/v1/auth/logout` | Registration & cookie-backed sessions (`HttpOnly; SameSite=Lax`, CSRF protected) |
| `GET /v1/me`, `PATCH /v1/me` | Current user profile, handle, follows, and notes |
| `GET /v1/me/history`, `POST /v1/me/bookmarks`, `DELETE /v1/me/history/:id` | Per-user graph/search history (graph requests are recorded automatically when signed in) and bookmarks |
| `POST /v1/me/follow`, `DELETE /v1/me/follow`, `POST /v1/me/notes` | Follow/unfollow remote Fediverse actors and publish public ActivityPub `Note`s signed with the user's own key |
| `GET /v1/admin/overview`, `POST /v1/admin/users/:id/{approve,reject,suspend}`, `POST /v1/admin/invites`, `DELETE /v1/admin/invites/:id`, `POST /v1/admin/crawl/seeds` | Admin approval, invite-code management, and batch crawl-seed feeding API |

### Feeding crawl seed lists

Admins and operators can bulk-queue Fediverse accounts to be crawled and indexed
for future suggestions in three ways (all accepting handles, `/@user` profile
URLs, or canonical ActivityPub IDs, while enforcing SSRF, opt-out, and per-host
daily budgets):

- **Admin UI (`/admin`)**: paste a list of accounts into **Feed Crawl Seeds** and click **Queue crawl seeds**.
- **Mix task (dev)**: `mix amic.seed_crawl --file seeds.txt --depth 2 --max-actors 100` (or pass accounts as positional arguments / `--file -` for stdin).
- **Production release**: `/opt/amic/current/bin/amic eval 'AmicApi.SeedCrawl.enqueue_file("/path/to/seeds.txt")'`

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

---

## Politeness across instances

Three layers, each catching what the one above it cannot.

### 1. Per-host rate limiting (`AmicCrawl.RateLimiter`)

One token bucket per host, continuous refill. Stops a single crawl from
hammering one instance.

### 2. `robots.txt` (`AmicCrawl.Robots`)

Amic fetches public ActivityPub documents, which `robots.txt` does not formally
govern. It honours it anyway: an operator who wrote "do not crawl me" has
expressed a wish, and a crawler that ignores it because the letter of a protocol
permits it is exactly the kind Amic exists not to be.

Implements the RFC 9309 subset that matters: group selection by longest
user-agent match, longest-match precedence between `Allow` and `Disallow`,
`*` and `$` wildcards, `Crawl-delay`.

**`Crawl-delay` is applied, not just parsed.** A declared delay is converted to a
rate (`5` seconds → `0.2` req/s) and pushed into the rate limiter for that host,
with the burst reduced to one — a delay is a request for spacing, and a burst
would violate its spirit. Parsing a delay and discarding it would look like
compliance without being it.

**Failure policy is asymmetric on purpose:**

| Situation | Result | Why |
|---|---|---|
| 404 / 410 | **allow** | Convention; treating absence as prohibition makes most of the Fediverse uncrawlable |
| 5xx / network error | **deny** | A server unwell enough to fail is not one to assume permission from |

Bodies are cached per host (`AmicCrawl.RobotsCache`), with a shorter TTL for
failures so a briefly-down host is retried sooner than one we already know.

### 3. Persistent daily budgets (`AmicStore.CrawlBudget`)

The frontier caps requests within one run. That is not enough: a scheduled crawl
restarting hourly would reset its allowance hourly and could hammer one host
indefinitely.

This table records requests per host per day, so a host's allowance is spent
once and stays spent. Per-host overrides are supported:

```elixir
config :amic_crawl,
  default_daily_limit: 500,
  host_daily_limits: %{"tiny.example" => 20}
```

**Fails closed.** If the budget check itself errors (database down), the crawl
denies rather than proceeding — a transient outage must not become an unbounded
crawl.

When a budget is exhausted the crawl stops with `stopped: :budget_exhausted` and
returns the deferred URLs, so a later run can resume.

Both robots and budgets can be disabled per crawl (`robots: :ignore`,
`budget: :ignore`) — used by the traversal tests, which exercise the walk rather
than politeness.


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

---

## Phase 2: the semantic layer

### Language identification (`AmicNlp.Language`)

Stopword-frequency detection over Catalan, English, Spanish, French, German,
Italian and Portuguese. Pure Elixir, no dependencies.

Catalan is included deliberately — Amic is a Catalan word, and Catalan-speaking
Fediverse communities are a target audience.

It returns `{:error, :undetermined}` rather than guessing when no language scores
above the threshold, because a wrong language tag is worse than no tag: language
is a **hard filter** in ranking, so a mistake would exclude the right people.

### Topic vectors (`AmicNlp.Topic`)

A curated lexicon maps terms to topics (`rust`, `elixir`, `fediverse`, `music`,
`cooking`, …). Counts are log-damped so one repeated word cannot dominate, then
L2-normalised so cosine similarity is length-independent.

**Why a lexicon rather than LSA proper:** true LSA needs a term-document matrix
and an SVD — expensive to maintain and hard to keep deterministic as the corpus
grows. A lexicon gives most of the benefit at a fraction of the complexity:

- **Deterministic** — same text, same vector. The ranking engine requires this.
- **Interpretable** — explanations say "posts about rust", not "dimension 47".
- **Incremental** — adding a topic is a one-line change, not a re-fit.

`AmicNlp.Embedder` is the behaviour a real embedding model would implement later.

### Profiles (`AmicNlp.Profile`)

An actor's topic vector is the merge of their per-post vectors, each already
normalised — so every post contributes equally regardless of length. Language and
topic are collected **independently**: a post can be clearly English while
mentioning no recognised topic, and it still contributes its language.

Optional recency weighting (`:recency_half_life_days`) down-weights older posts.

### Semantic edges

`AmicStore.GraphLoader` projects `actor_topics` onto `Graph.Actor.topics` and adds
bidirectional `:semantic` edges between actors whose cosine similarity clears
`:semantic_edge_min` (default `0.5`).

Crucially, `load_neighbourhood/3` expands over **shared topics as well as
follows**. Without that, an actor reachable only by subject matter would never
enter the graph and the semantic layer would have no effect on suggestions.

### Privacy

`posts` stores `content_hash`, `topics` and `langs` — never the body. Re-embedding
with a new model therefore requires a re-crawl, which is the accepted trade for
not retaining user text.

### Demo

```bash
mix run scripts/semantic_demo.exs
```

```
https://a.example/alice
  topics: %{"fediverse" => 0.53, "rust" => 0.85}
  langs:  ["en"]

https://d.example/dave
  topics: %{"rust" => 1.0}
  langs:  ["en"]

Graph: 2 actors, 2 edges
  alice -> dave %{semantic: 1.0}
  dave -> alice %{semantic: 1.0}

Suggestions for alice:
  dave (0.4799)
     - posts about fediverse, rust
```

`dave` is suggested on shared subject matter alone — there is no follow edge
between them.

### Live instance validation

```bash
mix run scripts/live_smoke.exs
```

Not part of `mix test` — it makes outbound requests to third-party servers.

**Production result verified on 2026-12-15:** `mastodon.social` returned 401
(`Request not signed`) for an unsigned actor fetch, then 200 for the same actor
with Amic's production signature, and 200 for its following-collection root.
The public key fingerprint remained unchanged throughout the interoperability
fix.

The actor is `https://amic.oeditus.com/actor`, with key ID
`https://amic.oeditus.com/actor#main-key`. Its type is
`["Service", "amic:Aggregator"]`. Advertising only `amic:Aggregator` previously
caused a 401 with `Unexpected object type for key`, despite a locally valid
signature. A reachable key ID alone is therefore insufficient: the remote
implementation must also recognize the signing actor.

The probe uses the configured persistent key, validates signed requests locally,
spaces requests by over one second, fetches at most one following root, and
does not enqueue crawls or alter the database. It prints public remote rejection
details instead of assuming every 401/503 has the same cause. Set
`AMIC_PROBE_ACTOR` to check another public HTTPS actor deliberately.


---

## Tests

```bash
mix test
```

947 tests:

| Suite | Covers |
|---|---|
| `amic_core` (279) | graph construction, edge accumulation, reweighting, **adjacency index correctness**, walk convergence and determinism, opt-out and language filtering, feature computation, fixture round-tripping, request validation (BCP 47, limits, subjects), suggestion invariants, request→suggestion end to end, **pruning trade-off**, **Rust/Elixir engine equivalence**, **Rust store equivalence**, **benchmark budgets**, **betweenness**, **bridges**, **reciprocity**, **why-not explanations**, **weighted path search**, **federated summaries** (privacy, k-anonymity, merge), **community fixture** |
| `amic_nlp` (113) | language detection across 8 languages (including Russian), tokenisation, topic extraction, **100-toot content analysis (hashtags + recurring multilingual terms + recency decay)**, damping, normalisation, similarity, profile merging, recency weighting, language/topic independence, LLM behaviour and graceful degradation, OpenAI adapter parsing, subject canonicalisation and grouping |
| `amic_activitypub` (44) | signature round-trip, tamper detection, header parsing with embedded commas, actor normalisation, collection pagination, **WebFinger resolution** |
| `amic_store` (130) | changeset validation, uniqueness, defaults, `GraphLoader` projection, directed edges, opt-out/non-discoverable/inactive flagging, neighbourhood depth semantics, topic projection, semantic edges, opt-out registry and its enforcement in ranking, **persistent daily budgets**, **deferred queue**, **instance health** (liveness, recency, k-floor, degradation), **local accounts, invite codes, approvals, sessions, encrypted keys, history**, end-to-end text-to-suggestion — all against real Postgres |
| `amic_crawl` (114) | rate limiter burst/refill/independence, **per-host rate overrides**, frontier depth and per-host budgets, crawler traversal, depth bounding, **deferral without stalling**, store failure resilience, **robots.txt parsing**, **robots enforcement**, **Crawl-delay applied to the limiter**, **budget enforcement**, **resume from the deferred queue**, robots cache, Oban queue partitioning, snooze-on-throttle, profile worker, topic/post persistence |
| `amic_api` (250) | every HTTP endpoint, **Fediverse URL/handle canonicalization**, language/subject filtering, all error paths, inbox activity dispatch, **opt-out spoofing refusal**, third-party request policy, signature verification, **Date validation**, **key cache**, **budget endpoints**, **peer summaries**, **hourly graph limit**, **public graph payload**, **web GUI**, **local user registration, invite codes, admin approval, transparent Fediverse OAuth2 login, per-user ActivityPub federation, and personal history**, delivery success and failure |
| `amic_cli` (17) | argument handling for all verbs, fixture loading, error paths |

Tests that touch the database run against `amic_test` inside a sandbox transaction.
`scripts/check_spec.exs` separately validates the 7 JSON examples in the FEP, and
`native/amic_walk_core` has 15 Rust unit tests (`cargo test`).

