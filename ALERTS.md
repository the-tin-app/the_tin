# Cloud features on Cloudflare — plan, and push price alerts

**Status:** plan + first slice of code, 2026-12-23. The server half of push price alerts is
built and tested on `feat/push-price-alerts`; nothing is deployed, no Cloudflare resource or
Apple credential exists yet, and the iOS client is not started. This file lives at the repo root
beside `SYNC.md` and `SHARING.md` because `docs/` is gitignored by project policy.

Principles carried over from `SYNC.md` / `SHARING.md`, and kept: **no accounts**, **opt-in**,
the server holds only what it needs, and **nothing it holds can be read as a person's collection
or wishlist**. Cloudflare only; the nightly pipeline on the SSDNodes box stays the catalog's
source of truth.

## Order and rough effort

| # | Feature | Server (Worker) | iOS | Needs Tomas |
|---|---|---|---|---|
| 1 | **Push price alerts** | ~1 day, **done** (this branch) | 3–4 days | APNs key, Team ID, KV namespace, secrets, App ID push capability |
| 2 | **Encrypted sync** (`SYNC.md`) | 3–4 days | 1.5–2 weeks (crypto, merge format, recovery-code UX) | R2 bucket (EU), policy update |
| 3 | **Trade match by link** | ~1 day | 3–4 days | none beyond #2's share bucket |
| 4 | **Read-only web viewer** | 1–2 days (site `/l/`-style page) | ~1 day (share-a-collection link) | none |

Why this order: alerts are the most-asked cloud feature, need no user data on the server at all,
and reuse the Worker, App Check and the nightly pipeline unchanged. Sync is the biggest build and
the one with the "lose your recovery code, lose your data" cost (`SYNC.md`), so it goes second
once alerts have proven the opt-in pattern. Trade match and the viewer are small once sharing
exists: they are the same encrypted-blob-plus-fragment-key design, with a compare step on the
phone or a render step in the browser.

Effort numbers are my estimates, not measured.

## 1. Push price alerts

### How it works

1. The user sets a target on a wishlist card ("tell me under $12"). **That** is the opt-in: the
   app asks for notification permission at that moment, not at launch.
2. The app registers its APNs device token with the Worker (`PUT /push/register`, App Check).
   Targets, cards and prices stay on the phone.
3. The nightly pipeline publishes catalog vN, then calls `POST /push/fanout`.
4. The Worker sends every registered token a **silent push**: `{"aps":{"content-available":1},"v":N}`.
5. The phone wakes, downloads the catalog delta it already knows how to fetch, compares it to its
   own targets, and posts a **local** notification if one was hit.

The server learns: this install has opted in, is production or sandbox, and last checked in. It
never learns what anyone is watching, and the push body contains nothing.

### What runs where

| Piece | Where | State |
|---|---|---|
| `PUT/DELETE /push/register`, `POST /push/fanout` | `tin-backup` Worker, `src/push.ts` | built, 24 tests |
| APNs token auth (ES256 JWT) and send | `src/apns.ts` | built, tested against a throwaway key |
| Token registry | **Workers KV**, namespace `PUSH_TOKENS`, key `t/<sha256(token)>` | not created |
| Trigger | nightly step 8, `functions/scripts/push-fanout.ts` | built, 4 tests |
| Registration + wake handling + local notification | iOS | **not started** |

**KV, not D1 or Durable Objects.** The registry is a set of independent tiny rows with a TTL;
no joins, no counters, no coordination. KV gives per-key expiry for free (180 days, renewed on
every launch). D1 would only be warranted for analytics we do not want. Durable Objects are not
needed because fan-out is paged and idempotent.

**Fan-out is paged, not queued.** Each call sends one page (default 40 tokens) and returns a
cursor; the pipeline loops until it is null. That keeps a call inside the Worker's subrequest
limit with no Cloudflare Queue to create. If the registry ever outgrows a nightly loop, switch
the same handler to a Queue consumer; the wire format does not change.

**Dead tokens clean themselves up:** APNs 410, `BadDeviceToken` and `DeviceTokenNotForTopic`
delete the entry. If APNs rejects *our* credentials, the run aborts with 502 and deletes
nothing, so a bad key can never empty the registry.

### Pipeline trigger

Step 8 of `functions/scripts/nightly-entrypoint.sh`, after the tiers are published:
`npx tsx scripts/push-fanout.ts "$NEXT_VERSION"`. It is skipped unless `PUSH_FANOUT_URL`
(`https://backupthetin.reyes.ai/push/fanout`) and `PUSH_TRIGGER_SECRET` are in the container's
environment, and a failure only raises the existing ntfy warning; it can never fail the catalog.
The container's env file needs the two new variables when Tomas is ready.

### APNs setup (Tomas)

1. Developer portal → Keys → create a key with **Apple Push Notifications service (APNs)**.
   Download the `.p8` once. Note its **Key ID** and the account **Team ID**.
2. Enable **Push Notifications** on the App ID `ai.reyes.thetin`.
3. iOS (later): add the push entitlement and `UIBackgroundModes: remote-notification` in
   `project.yml`. Debug builds get `aps-environment` development, so the client must send
   `env: "sandbox"` for TestFlight-from-Xcode and debug builds and `"production"` for the App
   Store and TestFlight; the Worker sends each token to the matching APNs host.

One key serves both hosts. Token-based auth means no yearly certificate renewal.

### Privacy and policy

- Stored: the APNs token (a device identifier) and its environment, with a timestamp. Key is a
  SHA-256 of the token so tokens do not appear in key listings.
- Not stored: IP address (used only as a rate-limit counter key, as for shares), card names,
  targets, prices, any account.
- Removal: opting out calls `DELETE /push/register`, which needs no App Check so it works if
  attestation is down. Entries also expire after 180 days of no renewal.
- **The privacy policy must be updated before this ships** (a new third party, Apple's push
  service, and a new stored identifier). Not done here: the live policy is Tomas's call.
- App Privacy label: a device-push token is "Device ID → App Functionality, not linked to
  identity" by our reading of Apple's wording; **confirm before submitting**.

### Rate limits and quotas

| Control | Value |
|---|---|
| Registrations per client IP | 10 / min (`PUSH_REGISTER_IP_LIMITER`, declared in `wrangler.jsonc`) |
| Body size | 1 KiB |
| Fan-out | bearer secret only; closed if the secret is unset |
| Page size | 40 default, `PUSH_BATCH` up to 500 |

Back-of-envelope, to be checked against Cloudflare's current pricing before launch: a nightly
run costs about one KV list, N KV reads and N APNs requests per N registered phones. At 10,000
opted-in phones that is a few hundred pages and well inside the paid plan; the free plan's
daily KV list and read caps would bind much earlier, so plan on the paid Workers plan before
the registry is large. APNs itself is free.

### What iOS must handle (the real risk)

Silent pushes are **best-effort**: iOS throttles them, drops them in Low Power Mode, and does not
deliver them to an app the user force-quit. So alerts can arrive late or not at all on a given
night. Mitigations, to build with the client: also check on app open, and register a
`BGAppRefreshTask` as a second chance. The UI must never promise "instant". If that is not
acceptable, the alternative is a visible push carrying the card (which means the server must know
the targets, which is exactly what this design avoids); that is a product decision for Tomas.

## 2. Encrypted sync

As designed in `SYNC.md`: per-device append-only encrypted segments on R2, merged on the phone,
recovery code the only key. Server: new `sync/` routes on `tin-backup` (same App Check gate and
write-secret pattern as `/share`), a dedicated EU bucket (`tin-sync`), per-device size and rate
limits, lifecycle on abandoned data. No D1: ciphertext cannot be queried. No Durable Objects:
devices never coordinate through the server. Biggest work is client crypto and the merge format.

## 3. Trade match by link

Two people each hold a share link (`SHARING.md`): my "have" list and your "want" list, both
encrypted. Matching happens on the phone after both decrypt, so the server still sees nothing.
Server work is minimal (maybe a "paste a friend's link" flow, no endpoint). Optional later:
a short-lived rendezvous object so two phones can exchange links by code.

## 4. Read-only web viewer

The `/l/<id>#key` page already renders a shared list in the browser with no server decryption.
Extending it to a whole collection means a larger encrypted blob (a sync snapshot, once #2
exists) and a richer renderer; same fragment-key rule, same "no longer shared" revocation.

## What I could not check

- **APNs from a Worker.** `fetch` to `api.push.apple.com` should work (HTTP/2 to the origin is
  automatic), but I have no APNs key, so the real request has never been made. The JWT is
  verified against a throwaway key in tests; Apple's acceptance of it is unverified.
- **Cloudflare limits and prices** quoted above are from memory, not looked up.
- **Type-checking.** `wrangler deploy --dry-run` bundles the Worker, and the tests run, but there
  is no `tsc` in the repo's Worker setup, so a strict type-check was not run.
- **KV `list` consistency.** KV is eventually consistent; a token registered in the last minute
  may miss that night's fan-out. Harmless for a daily push.
- **iOS** was not touched; nothing about wake-up behaviour on real devices is tested.

## What Tomas needs to provide

1. APNs auth key (`.p8`), Key ID, Team ID, and Push enabled on the App ID.
2. `npx wrangler kv namespace create PUSH_TOKENS`, then uncomment the `kv_namespaces` block in
   `workers/tin-backup/wrangler.jsonc` with the printed id.
3. `wrangler secret put APNS_KEY_P8` (paste the PEM), `wrangler secret put PUSH_TRIGGER_SECRET`
   (a long random string), and `APNS_KEY_ID` / `APNS_TEAM_ID` as vars.
4. `PUSH_FANOUT_URL` and the same `PUSH_TRIGGER_SECRET` in the nightly container's environment.
5. Decisions: silent-push best-effort is acceptable (above); privacy policy and App Privacy
   label wording; paid Workers plan before launch.
