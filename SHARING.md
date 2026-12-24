# Living share links — design and wire format

**Status:** built 2026-12-07 (app, Worker, site). Answers SYNC.md open question 3: sharing does
**not** wait for sync; it rides its own small transport with the same guarantee.

## What a user gets

Two kinds of link for the Wanted and For Trade lists, from the same share button:

| | Snapshot `/l?d=…` (unchanged) | **Live** `/l/<id>#<key>` (new) |
|---|---|---|
| Updates when the list changes | no | **yes**, debounced, and the open page refreshes itself |
| Revocable | no — nothing to delete | **yes** — "Stop sharing live link" deletes it |
| Size | truncates at ~1,800 URL chars | whole list (256 KiB ciphertext cap) |
| Uploaded | nothing | ciphertext only |
| Discord/Facebook unfurl | "12 cards wanted" | generic "A card list shared from The Tin" |
| Opens in the app | yes — trade → trade screen, want → shared want list | yes — fetched and decrypted on device, same routing |

The unfurl difference is the honest cost of the fragment: a crawler can't run our script or see
the key, so it can't know what's in the list. That is the property, not a bug.

## The guarantee

Same as SYNC.md: someone with full access to the bucket — including the operator — cannot read a
shared list. Concretely:

- The key is 32 random bytes in the URL **fragment**. Browsers never send a fragment to any
  server or in a `Referer`; the page also sets `referrer: no-referrer` and a CSP that lets it
  talk to exactly one origin.
- The server stores ciphertext under a **random 128-bit id**. No device id, account, install id
  or timestamp in it; R2's own upload time is the only metadata.
- Ownership is a **separate** 32-byte write secret that never leaves the device (Keychain,
  device-local). The Worker stores only its SHA-256, in the object's customMetadata.

## Wire format v1

    URL        https://thetinapp.com/l/<id>#<key>        id = 16 B, key = 32 B, base64url, unpadded
    blob       0x01 || nonce(12) || AES-256-GCM ciphertext || tag(16)
    AAD        UTF-8 "thetin-share-v1:" + id             (a blob can't be replayed under another id)
    plaintext  ShareList.encodeRaw(payload)              gzip(JSON, sorted keys) — the ?d= payload

Implemented in `ios/…/Collection/LiveShare.swift` (CryptoKit) and `site/assets/live-list.js`
(WebCrypto). A fixed test vector is opened by both test suites, so the two can't drift silently.

## Endpoints (tin-backup Worker, `backupthetin.reyes.ai`)

| | Auth | Notes |
|---|---|---|
| `GET /share/<id>` | none | CORS `*`, `no-cache` + ETag/304, noindex |
| `PUT /share/<id>` | App Check + `X-Share-Write` | first PUT claims the id; ≤ 256 KiB; must start `0x01` |
| `DELETE /share/<id>` | `X-Share-Write` only | idempotent; no App Check so revoking works when attestation doesn't |

Bucket: **`tin-shares`, EU jurisdiction**, key prefix `share/`, separate from the catalog bucket.
Rate limits, read limits and expiry land from the abuse-limits work (`shareLimits.ts`).

## Lifecycle in the app (`LiveShareModel`)

- **Create:** first tap on "Share a live link" generates id/key/secret, uploads, and only then
  hands out the URL — a link that 404s would read as "revoked". Later taps reuse it.
- **Keep current:** RootView watches the wishlist and the trade list from every screen and calls
  `listChanged`, debounced 3 s. Unchanged plaintext (SHA-256) is not re-uploaded. Nothing syncs on
  launch before the lists have loaded — uploading the empty pre-load state would blank the link.
- **Expiry:** the bucket deletes objects 90 days after their last upload. The app re-uploads an
  unchanged list once it's 60 days old, on the next change or launch.
- **Revoke:** DELETE, then forget locally. If the DELETE fails the link stays listed and the user
  is told it's still shared.

## Opening a link in the app

The association file claims `/l?d=…` and `/l/*`. `AppModel.handleDeepLink` routes both through
`openSharedList`: a trade list becomes the other side of a trade; a want list opens
`SharedWantListView`, which marks each card you own or have up for trade. A living link is fetched
(`GET /share/<id>`, the key stays on the device) and decrypted first; if that fails — revoked,
expired, offline, key cut short — the link is handed to the browser, whose page explains which.

## Deploy checklist

1. `wrangler r2 bucket create tin-shares --jurisdiction eu`
2. Lifecycle rule on `tin-shares`, prefix `share/`, delete after 90 days.
3. `npm run deploy` in `workers/tin-backup`; Pages deploys `site/` as usual.
4. Optional: `SHARE_API` env var on Pages to point the page at a non-production Worker.

## Trade match by link — built 2026-12-23 (`feat/trade-match`)

A friend's **want** link and **trade** link, matched against your tin on your phone
(`Collection/TradeMatch.swift`, `UI/Collection/TradeMatchView.swift`):

- **They have, you want** — their trade list ∩ your wishlist.
- **You have, they want** — their want list ∩ your unsold cards, trade-marked copies offered first.
- **Start a trade with these** opens the trade screen with both sides seeded (their matched lines
  at their stated condition, one copy of each of yours) and priced as usual.

Reached from a shared want list ("Match with their trade list") or a trade opened from a link
("Match with their want list"); the missing list is pasted on the match screen. **No new endpoint
and nothing new on the server:** a living link is fetched and decrypted exactly as opening it
already is, a snapshot link decodes from its own URL, and the match is never saved or sent.

Not built (a product call): a single "match me" link that carries both lists (needs a new payload
kind, which older apps would bounce to the browser, and a site update), and a short-lived
rendezvous code so two phones at a table can swap links without pasting.

## Read-only web viewer — built 2026-12-23 (`feat/web-viewer`)

**Settings → Data → "Share a view-only link to your tin"** makes a third living link, kind
`collection`: every unsold card, grouped by divider in the app's order, with quantity, condition
and grade. The `/l/<id>#<key>` page renders it with divider headings ("A tin of 240 cards").

- **Same transport, same guarantee.** Per-link key in the fragment, ciphertext on `tin-shares`,
  revocable, 90-day expiry after the last update, kept current by the same debounced refresh as
  the other two lists. No Worker change and no new endpoint.
- **Deliberately not the sync key.** Rendering a sync snapshot would mean giving the browser the
  sync root key: full read access to the space, every future edit included, revocable only by
  re-keying every device. A separate living link can be stopped with one tap.
- **No prices of any kind**, no purchase details, photos or sealed products. `ShareList` already
  keeps a collection total out of every link; a link to the whole tin is where that matters most.
- **Older apps** fail to decode the new kind and hand the link to the browser, which is where a
  collection link should open anyway. The app itself also opens received tin links in the browser.
- **Payload additions** are optional fields on `ShareList.Item`: `g` (grade label) and `b` (divider
  name); want and trade links are byte-identical to before.

Limits and open calls for Tomas: the 256 KiB share cap holds roughly 10–15k copies after gzip
(estimate, not measured); a larger tin gets "too large" — raise the cap for this kind, or
paginate. Whether market values should be an opt-in toggle is a product call (recommend: no).
The privacy policy's sharing paragraph should mention that a whole tin can now be shared.

## Follow-ups (not built)

- Rotate a link ("new link, old one stops working") as one action instead of stop + share.
