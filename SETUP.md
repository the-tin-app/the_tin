# Turning on card pages, sync and price alerts — one sitting

Updated 2026-12-24, 15:20 UTC, from what Cloudflare and Apple actually show (read-only checks from
the Mac mini) and Tomas's own terminal output. Tomas chose to **wait for the setup** before the next TestFlight build, so that build
has card pages, sync and price alerts all working.

Two local branches:
- `testflight/all-in-one` — everything combined; sync, price alerts and the whole-tin view link
  hidden in release builds. Builds and tests with no setup at all.
- `testflight/all-in-one-switch-on` — two commits on top: one switches all three on, adds the push
  entitlement and background mode, and binds `tin-sync` and `PUSH_TOKENS`; the other is the
  approved privacy policy. It already archives and signs with today's profile (checked locally;
  nothing uploaded).

**Keys and secrets never go in chat or in the repo.** They are typed into `wrangler secret put`
prompts and the nightly job's environment only. Every value written into a file below is an identifier.

Who: **Tomas** = only Tomas can do it (his accounts, his approval, or the repo is public).
**Claude** = Claude can do it from the Mac mini as soon as Tomas says yes.

## Where things stand

| | What | State |
|---|---|---|
| ✅ | Push Notifications on App ID `ai.reyes.thetin` | Already on |
| ✅ | "The Tin App Store" profile (`U392497D53`) includes push | Already does (`aps-environment: production`); **no new profile needed** |
| ✅ | `tin-shares` rule deleting `copy/` after 400 days (card pages) | Tomas, 2026-12-24 (`copy-expiry`) |
| ✅ | `tin-sync` bucket, EU | Tomas, 2026-12-24 14:59 UTC; bound as `SYNC` with `jurisdiction: eu` in the switch-on branch |
| ✅ | `PUSH_TOKENS` KV namespace | Tomas, 2026-12-24; id `81c57a0cd83b4f6fa59e7256df71362b`, bound in the switch-on branch |
| ✅ | Privacy policy wording | Tomas approved the summary ("Yes, use that"); in the switch-on branch. Read the exact text before the pull request |
| ✅ | APNs key | Tomas, 2026-12-24; Key ID `AULV27D479`, topic-specific to `ai.reyes.thetin` (Apple refused a team-scoped key: the account is at its key limit) |
| ✅ | Worker secrets `APNS_KEY_P8`, `PUSH_TRIGGER_SECRET` | Tomas, 2026-12-24; both listed by `wrangler secret list` (names only) |
| ✅ | `APNS_KEY_ID` in `wrangler.jsonc` | In the switch-on branch; Worker tests and dry run pass |
| ⬜ | Code on main, Worker and site deployed | Step 5 (live Worker last deployed in December, before any of this) |
| ⬜ | Privacy policy effective date | Step 4 (on the day it goes live) |
| ⬜ | Nightly job settings on the SSDNodes box | Step 6 |
| ⬜ | Checks, then the TestFlight build | Steps 7–8 |
| ⬜ | Cloudflare data processing terms; App Store privacy label | Steps 9–10 (before the App Store, not before TestFlight) |

## Step 1 — Create the APNs key · **Tomas** · 5 minutes

The App Store Connect API can't create push keys, so this has to be the website.

1. developer.apple.com → Account → **Certificates, IDs & Profiles** → **Keys** → `+`.
2. Key name `The Tin APNs`. Tick **Apple Push Notifications service (APNs)**. Configure: if asked,
   choose **Sandbox & Production**. Continue → Register.

   **Done 2026-12-24** as Key ID `AULV27D479`. The account is at its limit for team-scoped keys, so
   it is **Topic Specific** (`ai.reyes.thetin`), and may be **Production only**. That's fine for
   TestFlight and the App Store: their tokens are production tokens and go to `api.push.apple.com`.
   Only a build run from Xcode registers a sandbox token, which a Production-only key can't reach.
   The Worker counts those as `skipped` and carries on: it doesn't stop the night's alerts or delete
   any token. (A refusal for a production token still stops the run with `502 apns_auth`, because
   that means the key itself is wrong.)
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
Step 6 needs the same value on the SSDNodes box.

Setting a secret makes a new version of the live Worker with today's code. That's harmless: the
old code doesn't read these.

**Claude** can run the first line on your yes, given the file path; the key's contents never pass
through the chat. The second line is better done by you, because its value has to reach the SSDNodes box.

**Check:** `npx wrangler secret list` shows `APNS_KEY_P8` and `PUSH_TRIGGER_SECRET` (names only).
**Done 2026-12-24**: both are listed.

## Step 3 — Fill in the Key ID · **Claude** · 1 minute

In the switch-on branch, `workers/tin-backup/wrangler.jsonc`: replace the commented
`// "APNS_KEY_ID": "<APNS_KEY_ID>",` with `"APNS_KEY_ID": "<the Key ID from Step 1>",`. Then rerun the
Worker tests and `wrangler deploy --dry-run`.

**Check:** the dry run lists `env.APNS_KEY_ID` and `env.APNS_TEAM_ID ("GXP2X83CRN")`.
**Done**: `"APNS_KEY_ID": "AULV27D479"` is in the switch-on branch; 88 Worker tests pass and the dry
run lists both.

## Step 4 — The policy's effective date · **Claude** · 1 minute, on the day it goes live

The approved wording is in the switch-on branch with `Effective [GO-LIVE DATE]`. A site test
(`site/tests/privacy-date.test.mjs`) fails until a real date is there, so CI blocks the pull
request until this is done. Set it to the day of Step 5's deploy, right before pushing.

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

## Step 6 — The nightly job · **Tomas** (or the session with access to that box) · 15 minutes

The nightly catalog job runs on the **SSDNodes box** (since 2026-12-17; ALERTS.md says so too) and
publishes to the NAS. After each catalog release it calls `/push/fanout`. Add to the job's
container environment on the SSDNodes box (not the repo):
- `PUSH_FANOUT_URL=https://backupthetin.reyes.ai/push/fanout`
- `PUSH_TRIGGER_SECRET=<the value from Step 2>`

Then rebuild the `catalog-pipeline` image from `main` there, after tagging the current one
`rollback-<date>`. In October the NAS build needed a local `notify-reyes.patch` re-applied, or
run notifications silently stopped. Today's `nightly-entrypoint.sh` sends notifications to
`NTFY_URL` instead, so check whether the SSDNodes box's setup still uses that patch before you
rebuild. I can't see that box from here.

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
API on your yes; the privacy label answers are yours, as drafted below.

Later, not needed now: the Workers paid plan once several thousand phones have alerts on (ALERTS.md,
"Rate limits"), and an expiry rule for abandoned sync spaces once the app refreshes them
periodically (SYNC.md).

## Privacy policy and App Store wording

The approved policy text is in `site/privacy/index.html` on `testflight/all-in-one-switch-on`
(commit "docs(privacy): …"). It goes live in the same deploy that turns the features on.

**App Store privacy label** (App Store Connect → App Privacy), to confirm before submitting:
- Price alerts: **Identifiers → Device ID**, used for **App Functionality**, **not linked to the
  user**, not used for tracking. (Our reading of Apple's wording; ALERTS.md.)
- Sync and card records: encrypted end to end so we can't read them; our reading is that this
  is not "collected" in Apple's sense, but confirm against Apple's current definitions.

