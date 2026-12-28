# AmicApi

HTTP API, ActivityPub inbox/federation layer, and self-contained web GUI for Amic.

## Highlights

- **FEP-7e9f aggregator & capability discovery:** `/actor` (with FEP-844e `generator.implements`), `/.well-known/webfinger`, `/.well-known/nodeinfo`, `/nodeinfo/2.1` (NodeInfo 2.1 / FEP-f1d5), `/inbox`, `/v1/suggestions`, `/v1/optout`, `/v1/bridges`, `/v1/reciprocal`, `/v1/why-not/:ap_id/:actor`, `/v1/graph/:ap_id`, `/v1/search`.
- **OpenAPI 3.0.3 & Swagger UI:** machine-readable OpenAPI specification at `/openapi.json` (plus static `docs/openapi.json`) and a self-contained, zero-CDN interactive Swagger explorer at `/swagger` (`/docs/swagger`) covering all HTTP and ActivityPub endpoints, schemas, and authentication schemes (`HttpSignature`, `SessionCookie`, `CsrfToken`).
- **Fediverse actor canonicalization:** `AmicApi.ActorId` resolves handles (`@user@host`, `!comm@host`) and profile URLs across Mastodon, Misskey, Lemmy, Friendica, PeerTube, BookWyrm, Pixelfed, Pleroma/Akkoma, GoToSocial, WordPress, and WriteFreely.
- **Local Fediverse node & federated OAuth login:** transparent "Sign in with Fediverse" via dynamic OAuth2 registration (`POST /v1/auth/fediverse/start`, `GET /v1/auth/fediverse/callback`), plus local registration with invite codes (instant) or admin approval (`/admin`), per-user ActivityPub `Person` actors (`/users/:username`, `/@:username`, per-user `/inbox`, `/outbox`, `/followers`, `/following`, `/statuses/:id`), cookie sessions with CSRF protection, and personal graph/search history & bookmarks (`/account`, `/v1/me/*`).

Bootstrap an admin account in development with:

```sh
mix amic.create_admin <username> <password>
```
