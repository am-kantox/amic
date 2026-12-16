# AmicStore

PostgreSQL persistence layer (`AmicStore.Repo`) for Amic.

## Responsibilities

- **Graph & semantic storage:** `Actor`, `Follow`, `Post`, `ActorTopic`, `GraphLoader`.
- **Politeness & compliance:** `OptOut`, `CrawlBudget`, `DeferredQueue`, `InstanceHealth`, `RequestWindow`.
- **Local Fediverse accounts & federated OAuth (`AmicStore.Accounts` & `AmicStore.Crypto`):** `LocalUser` (PBKDF2-HMAC-SHA256 passwords, AES-256-GCM encrypted RSA-2048 keys, optional `external_ap_id` for federated login), `InviteCode`, `UserSession`, `UserHistory`, `LocalUserFollow`, `LocalUserNote`, `FediverseOAuthApp`, and `FediverseOAuthState`.

Bootstrap an admin account from a Mix release with:

```sh
bin/amic eval 'AmicStore.Release.create_admin("yourhandle", "a-strong-password")'
```
