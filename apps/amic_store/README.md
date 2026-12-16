# AmicStore

PostgreSQL persistence layer (`AmicStore.Repo`) for Amic.

## Responsibilities

- **Graph & semantic storage:** `Actor`, `Follow`, `Post`, `ActorTopic`, `GraphLoader`.
- **Politeness & compliance:** `OptOut`, `CrawlBudget`, `DeferredQueue`, `InstanceHealth`, `RequestWindow`.
- **Local Fediverse accounts (`AmicStore.Accounts` & `AmicStore.Crypto`):** `LocalUser` (PBKDF2-HMAC-SHA256 passwords, AES-256-GCM encrypted RSA-2048 keys), `InviteCode`, `UserSession`, `UserHistory`, `LocalUserFollow`, and `LocalUserNote`.

Bootstrap an admin account from a Mix release with:

```sh
bin/amic eval 'AmicStore.Release.create_admin("yourhandle", "a-strong-password")'
```
