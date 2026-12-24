# Turning on card pages, sync and price alerts — one sitting

Updated 2026-12-24, 15:05 UTC, from what Cloudflare and Apple actually show (read-only checks from
the Mac mini). Tomas chose to **wait for the setup** before the next TestFlight build, so that build
has card pages, sync and price alerts all working.

Two local branches:
- `testflight/all-in-one` — everything combined; sync, price alerts and the whole-tin view link
  hidden in release builds. Builds and tests with no setup at all.
- `testflight/all-in-one-switch-on` — one commit on top that switches all three on, adds the push
  entitlement and background mode, and binds `tin-sync` and `PUSH_TOKENS`. It already archives and
  signs with today's profile (checked locally; nothing uploaded).

**Keys and secrets never go in chat or in the repo.** They are typed into `wrangler secret put`
prompts and the NAS environment only. Every value written into a file below is an identifier.

Who: **Tomas** = only Tomas can do it (his accounts, his approval, or the repo is public).
**Claude** = Claude can do it from the Mac mini as soon as Tomas says yes.

## Where things stand

| | What | State |
|---|---|---|
| ✅ | Push Notifications on App ID `ai.reyes.thetin` | Already on |
| ✅ | "The Tin App Store" profile (`U392497D53`) includes push | Already does (`aps-environment: production`); **no new profile needed** |
| ✅ | `tin-shares` rule deleting `copy/` after 400 days (card pages) | Exists (`copy-expiry`) |
| ✅ | `tin-sync` bucket, EU | Exists (created 2026-12-24 14:59 UTC) |
| ✅ | `PUSH_TOKENS` KV namespace | Exists, id `81c57a0cd83b4f6fa59e7256df71362b`, already in the switch-on branch |
| ⬜ | APNs key and its Key ID | Step 1 |
| ⬜ | Worker secrets `APNS_KEY_P8`, `PUSH_TRIGGER_SECRET` | Step 2 (none set today) |
| ⬜ | `APNS_KEY_ID` in `wrangler.jsonc` | Step 3 |
| ⬜ | Privacy policy wording | Step 4 |
| ⬜ | Code on main, Worker and site deployed | Step 5 (live Worker last deployed in December, before any of this) |
| ⬜ | Nightly job settings on the NAS | Step 6 |
| ⬜ | Checks, then the TestFlight build | Steps 7–8 |
| ⬜ | Cloudflare data processing terms; App Store privacy label | Steps 9–10 (before the App Store, not before TestFlight) |

## Step 1 — Create the APNs key · **Tomas** · 5 minutes

The App Store Connect API can't create push keys, so this has to be the website.

1. developer.apple.com → Account → **Certificates, IDs & Profiles** → **Keys** → `+`.
2. Key name `The Tin APNs`. Tick **Apple Push Notifications service (APNs)**. Configure: if asked,
   choose **Sandbox & Production**. Continue → Register.
3. **Download** the `.p8` (only possible once). Save it on the Mac mini as
   `~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8` next to the ASC key, and in your password
   manager. Not in the repo, not iCloud Drive.
4. Note the **Key ID** (10 characters, on the key's page). It's an identifier, fine to tell Claude.

**Check:** the key is listed under Keys with "Apple Push Notifications service" enabled.

## Step 2 — Put the two secrets on the Worker · **Tomas** (or **Claude**, see below) · 3 minutes

In `workers/tin-backup` on the Mac mini (wrangler there is already signed in to Tomas@reyes.ai's
account):
```
npx wrangler secret put APNS_KEY_P8 < ~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8
openssl rand -base64 48 | tee /dev/tty | npx wrangler secret put PUSH_TRIGGER_SECRET
```
The second line shows the new trigger secret once on screen: put it in your password manager now;
Step 6 needs the same value on the NAS.

Setting a secret makes a new version of the live Worker with today's code. That's harmless: the
old code doesn't read these.

**Claude** can run the first line on your yes, given the file path; the key's contents never pass
through the chat. The second line is better done by you, because its value has to reach the NAS.

**Check:** `npx wrangler secret list` shows `APNS_KEY_P8` and `PUSH_TRIGGER_SECRET` (names only).

## Step 3 — Fill in the Key ID · **Claude** · 1 minute

In the switch-on branch, `workers/tin-backup/wrangler.jsonc`: replace the commented
`// "APNS_KEY_ID": "<APNS_KEY_ID>",` with `"APNS_KEY_ID": "<the Key ID from Step 1>",`. Then rerun the
Worker tests and `wrangler deploy --dry-run`.

**Check:** the dry run lists `env.APNS_KEY_ID` and `env.APNS_TEAM_ID ("GXP2X83CRN")`.

## Step 4 — Sign off the privacy wording · **Tomas** · 10 minutes to read

The drafts are at the end of this file. Say yes (or what to change) and **Claude** applies them to
`site/privacy/index.html` in the switch-on branch with a new effective date, so they go live in the
same deploy that turns the features on — not before.

## Step 5 — Get it to main and deploy · **Tomas** · 15 minutes plus CI

The Worker and the site deploy from `main` (`.github/workflows/deploy-web.yml`): a push to `main`
touching `site/` or `workers/tin-backup/` runs the tests, then waits for approval of the
**production** environment. The repo is public, so pushing publishes the code; only Tomas pushes
or merges.

1. Push `testflight/all-in-one-switch-on` (it contains all of `testflight/all-in-one`) and open a
   pull request into `main`. Or into `staging` first for the site preview at
   staging.thetinapp.pages.dev.
2. Wait for CI: Worker tests and `wrangler deploy --dry-run`, site tests, functions tests.
3. Merge, then GitHub → Actions → **Deploy web** → the run → **Review deployments** → approve
   `production`.

What each feature needs on main:

| For | Must be on main |
|---|---|
| Card pages | `workers/tin-backup/src/share.ts` (`COPY_ROUTE`) and `src/index.ts` routing `/copy/`; the site's `copy-record.js` and `/c/` record section |
| Whole-tin view links | the site's `/l/` collection renderer; no Worker change |
| Sync | `workers/tin-backup/src/sync.ts`, its routing and rate limits, the `SYNC` binding |
| Price alerts | `src/push.ts`, `src/apns.ts`, routing, `PUSH_REGISTER_IP_LIMITER`, the `PUSH_TOKENS` binding and APNs vars; `functions/scripts/push-fanout.ts` and `nightly-entrypoint.sh` for the nightly image |

**Check:** Step 7.

## Step 6 — The nightly job · **Tomas** (or the NAS session) · 15 minutes

The nightly container calls `/push/fanout` after each catalog release. On the NAS, add to the
`catalog-pipeline` container's environment (not the repo):
- `PUSH_FANOUT_URL=https://backupthetin.reyes.ai/push/fanout`
- `PUSH_TRIGGER_SECRET=<the value from Step 2>`

Then rebuild `catalog-pipeline:latest` from `main`, after tagging the current image
`rollback-<date>`. **Re-apply the local `notify-reyes.patch` before building**, or the nightly
alerts to notify.reyes.ai silently stop.

**Check:** the next night's log has no "push price alerts SKIPPED" line.

## Step 7 — Check the live server · **Claude** · 2 minutes

| Request | Today | After Step 5 |
|---|---|---|
| `curl -s -o /dev/null -w '%{http_code}\n' https://backupthetin.reyes.ai/copy/x` | `401` | `404` |
| `curl -s -o /dev/null -w '%{http_code}\n' https://backupthetin.reyes.ai/sync/x` | `401` | `404` |
| `curl -s -o /dev/null -w '%{http_code}\n' https://backupthetin.reyes.ai/push/register` | `401` | `405` |

A `503` after Step 5 means a binding is missing from the deployed config.

## Step 8 — The TestFlight build · **Claude**, on Tomas's yes · 20 minutes

From `testflight/all-in-one-switch-on` on the Mac mini:
`ASC_ISSUER=… ASC_KEY_ID=ZZ789323B4 ios/scripts/deploy-testflight.sh 57`. Version 1.0.8, build 57.

Then on a phone (make a backup in the app first): publish a card and open its label from another
phone (COPIES.md, "Trying it with a real card"); turn on sync, then join on a second device with
the recovery code; turn on price alerts and set a wishlist target just under today's price — the
alert comes after the next nightly run, if iOS lets the silent push through.

## Step 9 — Cloudflare data processing terms · **Tomas** · before the App Store

Sync makes Cloudflare a processor of (encrypted) personal data (SYNC.md, "Legal"), so a Data
Processing Addendum with Cloudflare is needed. Check in the Cloudflare dashboard that it applies to
this account. I couldn't check where it's shown, or whether self-serve accounts accept it
automatically.

## Step 10 — App Store version and privacy label · **Tomas** · before submitting

Create the **1.0.8** version record in App Store Connect (none exists; TestFlight didn't need one)
and update App Privacy as drafted below. **Claude** can create the version record through the ASC
API on your yes; the privacy label answers are yours.

Later, not needed now: the Workers paid plan once several thousand phones have alerts on (ALERTS.md,
"Rate limits"), and an expiry rule for abandoned sync spaces once the app refreshes them
periodically (SYNC.md).

## Drafts for Step 4 and Step 10 — privacy policy and App Store wording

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

