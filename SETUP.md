# Turning on card pages, sync and price alerts — one sitting

Written 2026-12-24 for the combined build on `testflight/all-in-one`. Everything in that build
works on the phone today. Three features also need a server or Apple setup, and until it is done
the app hides them (sync, price alerts) or explains they aren't available yet (Publish):

| Feature | Needs Cloudflare | Needs Apple | Hidden until done? |
|---|---|---|---|
| **Card pages** (Publish a card's record) | Worker update + one lifecycle rule | — | No: Publish says "isn't available yet" |
| **Sync** | Worker update + `tin-sync` bucket | — | Yes: `SyncFeature.available` is off |
| **Price alerts** | Worker update + `PUSH_TOKENS` namespace + 2 secrets | Push key + new profile | Yes: `PushAlertsFeature.available` is off |
| **Whole-tin view link** | Website update only (from main) | — | Yes: `TinViewLinkFeature.available` is off |

Do the steps in order. Some steps can only be done by **Tomas** (his accounts, his approval, or
because the repo is public). The others can be done by **Claude** once Tomas says go.

**Keys and secrets never go in chat or in the repo.** The APNs key (`.p8`) and the push trigger
secret are typed straight into `wrangler secret put` prompts and the NAS environment. Every value
below that is written into a file is an identifier, not a secret (bucket names, a KV namespace
id, the APNs Key ID, the Team ID).

---

## Part 1 — Apple (Tomas, in the developer portal) · about 15 minutes · price alerts only

Skip this whole part if price alerts can wait. Card pages and sync don't need it.

1. **Create the push key.** developer.apple.com → Certificates, IDs & Profiles → **Keys** → `+` →
   name it `The Tin APNs` → tick **Apple Push Notifications service (APNs)** → Continue → Register →
   **Download** the `.p8`. You can only download it once. Keep it in your password manager, not in
   the repo or iCloud Drive.
   - Note the **Key ID** (10 characters, shown on the key's page). It goes in step 3.3.
   - The **Team ID** is `GXP2X83CRN` (already in `ios/project.yml`).
2. **Turn on Push for the app.** Identifiers → `ai.reyes.thetin` → tick **Push Notifications** →
   Save. Leave the widget's ID (`ai.reyes.thetin.TheTinWidgets`) alone; it doesn't need push.
3. **Regenerate the app's App Store profile.** Profiles → **The Tin App Store** (id `U392497D53`)
   → Edit → Save → Download, then double-click it on the Mac mini so it lands in
   `~/Library/MobileDevice/Provisioning Profiles`. The old one doesn't include Push, and a build
   with the push entitlement won't sign with it. "The Tin Widgets App Store" stays as it is.

## Part 2 — Cloudflare (Tomas, terminal on the Mac mini) · about 10 minutes

Run these in `workers/tin-backup`, logged in with `npx wrangler login` as the account that owns
`backupthetin.reyes.ai`. None of them changes the live Worker; they only create storage.

1. **Card pages — expire old records.** Published records live under `copy/` in `tin-shares`.
   ```
   npx wrangler r2 bucket lifecycle list tin-shares -J eu
   npx wrangler r2 bucket lifecycle add tin-shares copy-expiry copy/ --expire-days 400 -J eu
   ```
   The first command should already show `share-expiry` (90 days, `share/`). If it doesn't, add it
   too: `npx wrangler r2 bucket lifecycle add tin-shares share-expiry share/ --expire-days 90 -J eu`.
2. **Sync — create the bucket.**
   ```
   npx wrangler r2 bucket create tin-sync --jurisdiction eu
   ```
   There is no expiry rule for `tin-sync` yet, on purpose: a phone that never edits never
   rewrites its snapshot, so "untouched for N days" would delete live tins. That rule comes later,
   with a periodic refresh like the card pages have.
3. **Price alerts — create the token registry.** (Skip if Part 1 was skipped.)
   ```
   npx wrangler kv namespace create PUSH_TOKENS
   ```
   It prints an `id`. That id is not a secret; tell Claude it, or paste it into step 3.2 yourself.
4. **Plan.** The free Workers plan is fine for card pages and sync at today's size. Price alerts
   read every registered phone each night; past a few thousand opted-in phones the free plan's
   daily KV limits bind, so plan on the paid plan before alerts are announced (ALERTS.md, "Rate
   limits"). Nothing to do today.
5. **Data processing terms.** Sync makes Cloudflare a processor of (encrypted) personal data
   (SYNC.md, "Legal"), so a Data Processing Addendum with Cloudflare is needed. Check in the
   Cloudflare dashboard that it applies to this account (I couldn't check where it's shown, or
   whether self-serve accounts accept it automatically).

## Part 3 — The repo changes that switch things on (Claude, local commits) · Tomas says go

These are one small commit on top of `testflight/all-in-one`. They must come **after** Part 2:
a Worker deploy that names a bucket or namespace that doesn't exist fails.

1. `workers/tin-backup/wrangler.jsonc` — uncomment the sync binding:
   `{ "binding": "SYNC", "bucket_name": "tin-sync", "jurisdiction": "eu" }`
2. `workers/tin-backup/wrangler.jsonc` — uncomment `kv_namespaces` with the id from 2.3:
   `"kv_namespaces": [{ "binding": "PUSH_TOKENS", "id": "<PUSH_TOKENS namespace id>" }]`
3. `workers/tin-backup/wrangler.jsonc` — add to `vars`:
   `"APNS_KEY_ID": "<Key ID from 1.1>", "APNS_TEAM_ID": "GXP2X83CRN"`
4. `ios/project.yml` — add `remote-notification` to `UIBackgroundModes`;
   `ios/TheTin/TheTin.entitlements` — add `aps-environment` = `production`.
   **Only after Part 1.3**, or the TestFlight archive fails to sign.
5. Turn the switches on for release builds: `SyncFeature.available`
   (`ios/TheTin/Sources/Sync/SyncService.swift`), `PushAlertsFeature.available`
   (`ios/TheTin/Sources/Services/PushRegistration.swift`) and `TinViewLinkFeature.available`
   (`ios/TheTin/Sources/UI/Settings/CollectionShareSection.swift`). The last one, the whole-tin
   view link, needs no Cloudflare or Apple setup, only the website from Part 4: the live `/l/`
   page shows any link that isn't a trade list as a wanted list.
6. The privacy policy edits in Part 8, once Tomas has signed off the wording.

Any feature can be left out: skip its lines and its switch stays off.

## Part 4 — Getting it to main (Tomas) · the live server only updates from main

The Worker and the website deploy from `main` (`.github/workflows/deploy-web.yml`): a push to
`main` that touches `site/` or `workers/tin-backup/` runs the tests, then waits for approval of the
**production** environment before deploying. The repo is public, so pushing publishes the code.
Only Tomas pushes or merges.

What has to be on `main` before the live server can do each thing:

| For | Must be on main |
|---|---|
| Card pages | `workers/tin-backup/src/share.ts` (`COPY_ROUTE`), `src/index.ts` routing `/copy/`, and the site's `copy-record.js` + `/c/` record section (all from `feat/physical-copies`) |
| Whole-tin view links | the site's `/l/` collection renderer (`feat/web-viewer`); no Worker change |
| Sync | `workers/tin-backup/src/sync.ts`, its routing, its rate limits in `wrangler.jsonc`, and the `SYNC` binding from 3.1 |
| Price alerts | `workers/tin-backup/src/push.ts`, `src/apns.ts`, routing, `PUSH_REGISTER_IP_LIMITER`, 3.2 and 3.3; and `functions/scripts/push-fanout.ts` + `nightly-entrypoint.sh` for the nightly image |

Steps:
1. Push `testflight/all-in-one` and open a pull request into `main` (or into `staging` first, if
   you want the site preview at staging.thetinapp.pages.dev before production).
2. Wait for CI (`ci.yml`: Worker tests + `wrangler deploy --dry-run`, site tests, functions).
3. Merge. `Deploy web` starts; **approve the production environment** in GitHub Actions.
4. If the Worker must go live before a merge, `Deploy web` → Run workflow → branch
   `testflight/all-in-one`, target `production`, what `worker`. It still needs the approval.

## Part 5 — Secrets (Tomas, terminal, after the Part 4 deploy) · price alerts only

In `workers/tin-backup`:
```
npx wrangler secret put APNS_KEY_P8
npx wrangler secret put PUSH_TRIGGER_SECRET
```
- `APNS_KEY_P8`: paste the whole contents of the `.p8` file, including the BEGIN and END lines,
  at the prompt.
- `PUSH_TRIGGER_SECRET`: make one with `openssl rand -base64 48` and paste it. Keep it for Part 6.

Without these, `/push/register` still works and `/push/fanout` refuses every call, so nothing is
sent. That's the safe failure.

## Part 6 — The nightly job (Tomas, or the NAS session) · price alerts only

The nightly container calls `/push/fanout` after each catalog release. It needs two environment
variables on the NAS (not in the repo):
- `PUSH_FANOUT_URL=https://backupthetin.reyes.ai/push/fanout`
- `PUSH_TRIGGER_SECRET=<the same value as Part 5>`

Then rebuild `catalog-pipeline:latest` from `main`. **Re-apply the local `notify-reyes.patch`
before building**, or the nightly alerts to notify.reyes.ai silently stop. Tag the current image
`rollback-<date>` first. Without the variables the job logs "push price alerts SKIPPED" and
carries on.

## Part 7 — Check it from a terminal (anyone) · 2 minutes

| Check | Before setup | After |
|---|---|---|
| `curl -s -o /dev/null -w '%{http_code}\n' https://backupthetin.reyes.ai/copy/x` | `401` (no route yet) | `404` |
| `curl -s -o /dev/null -w '%{http_code}\n' https://backupthetin.reyes.ai/sync/x` | `401` or `503` | `404` |
| `curl -s -o /dev/null -w '%{http_code}\n' https://backupthetin.reyes.ai/push/register` | `401` or `503` | `405` |

Then on a phone with the next TestFlight build: publish a card and open its label from another
phone (COPIES.md, "Trying it with a real card"); turn sync on, then join on a second device with
the recovery code; turn price alerts on and set a wishlist target just under today's price.

## Part 8 — Privacy policy and App Store wording (Tomas signs off)

The live policy (`site/privacy/index.html`, effective December 21, 2026) describes shared lists
only. It should change **in the same deploy** that turns each feature on, not before. Drafts:

**Short version** (replace the sentence about shared lists):
> If you choose to share a list, your whole tin, or a card's record by link, or to turn on sync,
> an encrypted copy is stored with us; we can't read it, and you can delete it from the app. If
> you turn on price alerts, we store your phone's notification address so Apple can wake the app,
> and nothing about your cards.

**What we collect** — add three bullets after "Shared lists":
> - **Your whole tin, view-only — only if you share it.** Works exactly like a shared list: encrypted
>   on your phone, key only in the link, no prices or purchase details, deleted when you stop
>   sharing or 90 days after your last change.
> - **A card's record — only if you publish it.** When you publish a card, the app encrypts that
>   card's details and history on your phone and uploads them under a random identifier. The key is
>   in the link printed on the card's label, so anyone holding the label can read the record. It is
>   kept up while the app is in use, taken down when you unpublish or delete the card, and deleted
>   400 days after the app last refreshed it. Stored by Cloudflare in the European Union.
> - **Sync — only if you turn it on.** Your tin is encrypted on your phone with a key only your
>   devices and your recovery code hold, and stored by Cloudflare in the European Union. We can see
>   how many devices use a sync space, when they write and how large the writes are, but not what
>   is in them. Photos are not synced.
> - **Price alerts — only if you turn them on.** Your phone's push notification token (an
>   identifier Apple issues for sending notifications to this app on this phone) and whether it is
>   a test or App Store build, with the date it was registered. Your wishlist and target prices
>   never leave your phone: the nightly notification only wakes the app, which checks your targets
>   itself. Deleted when you turn alerts off, or 180 days after the app last renewed it.

**What we don't collect** — change "with one exception you control: a list you choose to share by
link" to "with exceptions you control: a list, your tin, or a card's record that you share or
publish by link, and sync if you turn it on — all of which reach us only in encrypted form".

**Third-party services** — Cloudflare's line becomes "(content delivery for card data; storage of
encrypted shared lists, card records and synced tins, in the EU; the price alert registry)". Apple's
line adds "push notifications for price alerts, if you turn them on".

**Data deletion** — add:
> Unpublishing a card, or deleting it, deletes its record. Deleting synced data in Settings → Sync
> removes your synced tin from our storage immediately. Turning off price alerts
> deletes your notification token. If you no longer have the app, email us and we'll explain what
> we need to find the data without the key.

**App Store privacy label** (App Store Connect → App Privacy), to confirm before submitting:
- Price alerts: **Identifiers → Device ID**, used for **App Functionality**, **not linked to the
  user**, not used for tracking. (Our reading of Apple's wording; ALERTS.md.)
- Sync and card records: encrypted end to end so we can't read them; our reading is that this
  is not "collected" in Apple's sense, but confirm against Apple's current definitions.

## Part 9 — The app build

- TestFlight: `ios/scripts/deploy-testflight.sh <build>` on the Mac mini, after Part 3 if the
  switches should be on, or as it stands with sync and alerts hidden.
- App Store: create the **1.0.8** version record in App Store Connect before submitting (none
  exists; the TestFlight upload didn't need one), and update the privacy label (Part 8).
