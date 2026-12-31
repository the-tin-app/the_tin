# tin-backup

Cloudflare Worker on `backupthetin.reyes.ai`. Serves the catalog tiers and scanner pack
from R2 behind Firebase App Check, and hosts encrypted share lists under `/share/<id>`, published card
records under `/copy/<id>` (COPIES.md), (once the `tin-sync` bucket exists) end-to-end encrypted sync
under `/sync/<space>` — see `SYNC.md`, "Implementation" — and (once configured) the push price-alert
token registry under `/push/*` — see `ALERTS.md` at the repo root.

## Share-list abuse limits

All in `src/shareLimits.ts`; numbers are constants there and in `wrangler.jsonc`.

| Control | Value | Where |
|---|---|---|
| App Check on PUT | required (DELETE needs only the write secret, so revoking works when attestation is down) | `guardUpload` |
| Object size cap | 256 KiB | `SHARE_MAX_BYTES`, enforced while streaming |
| Writes per client IP | 20 / min | `SHARE_WRITE_IP_LIMITER` |
| Writes per share id | 6 / min | `SHARE_WRITE_ID_LIMITER` |
| Reads per client IP | 120 / min | `SHARE_READ_IP_LIMITER` |
| Expiry after last upload | 90 days | `SHARE_TTL_DAYS` + R2 lifecycle rule |

Rate limits are per Cloudflare location and approximate (that is how the binding works),
so they bound cost rather than meter it exactly. Over the limit returns `429` with
`Retry-After: 60`.

### One-time setup: the expiry rule

Every upload replaces the object, which restarts its age, so lists still being edited
never expire. Run once against the share bucket (EU jurisdiction):

    npx wrangler r2 bucket lifecycle add tin-shares share-expiry share/ --expire-days 90 -J eu

Published copy records (`/copy/<id>`, COPIES.md §4) use the same bucket under `copy/`, with a longer
life so a label on a slab keeps working; the app refreshes them well before it runs out:

    npx wrangler r2 bucket lifecycle add tin-shares copy-expiry copy/ --expire-days 400 -J eu

Keep `--expire-days` equal to `SHARE_TTL_DAYS` (and `COPY_TTL_DAYS` for `copy/`). R2 can take up to a day to delete an
expired object, so the Worker also hides anything older than the TTL on read.

## Catalog expiry and freshness (`GET /health/catalog`)

Old catalogs in the main bucket expire after 21 days (rule added 2026-12-30):

    npx wrangler r2 bucket lifecycle add tin-artifacts old-catalogs catalog/ --expire-days 21

The nightly job uploads new catalogs and rewrites `catalog/manifest.json` every night, so the current
ones never reach that age unless the job stops. `/health/catalog` says so in time: `200` while the
manifest is at most 72 hours old, `503` after that or if it is missing. It needs no App Check and
returns only the upload time and age. `.github/workflows/monitor.yml` calls it every 15 minutes.

## Exchange rate (`GET /rates`)

The euro/dollar switch in the app converts prices with the European Central Bank's daily
reference rate. `src/rates.ts` fetches `eurofxref-daily.xml` at most once every four hours per
location, checks the USD rate is plausible (0.5–2.5 USD per EUR, a real date, not in the future),
and keeps the last good answer for 30 days in the Cache API so it can still answer, marked
`"stale": true`, while the bank is unreachable. With no answer at all it returns 503.

Same App Check as the catalog. The request to the bank is a fixed GET with one `accept` header:
nothing from the phone's request (headers, query, address) is passed on.

```json
{ "usdPerEur": 1.0412, "date": "2026-12-24", "source": "Source: ECB statistics", "stale": false }
```

The app shows the date and "Source: ECB statistics" wherever it uses the rate.
