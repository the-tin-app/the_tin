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

## Binders (1.0.9)

A digital binder (COPIES.md) shares the same way: same blob, same `/share/<id>`, same expiry. What
differs:

- **One link per binder,** kept by `BinderShareModel` (Keychain, `links.binder`). Deleting a shared
  binder takes its link down first, and nothing is deleted if that fails.
- **Payload:** `k: "binder"`, `b: {n: name, r: rows, c: columns, h: cover color}`, and per card `o`
  (the pocket, counted from the first) and `f` (the printing as the app stores it). No quantity,
  condition or grade, and nothing that says which cards the sender owns.
- **Living links only.** A set doesn't fit in a URL.
- **Opening one:** the app shows it against your own tin with "Add to my binders". An app before 1.0.9
  doesn't know the kind and opens the web page, which draws the pages (`renderBinder`).
- **Deploy the site before the app that makes these links.** The older page calls a binder "N cards
  wanted".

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

## The unfinished trade (1.0.9)

What's on the trade table is kept as it changes, in `unfinished-trade.json` on the phone
(`UnfinishedTrade`): your rows by id and count, their cards whole, cash with the currency it was
typed in. It is not in the tin's file, the backup or sync. Opening the trade screen puts it back; a
card of yours that is gone comes off, a smaller stack is capped, and the screen says so. Completing
the trade clears it, undoing the trade brings it back, and "Start over" asks first. A friend's list or
a trade match opened while there is one asks what to do: nothing is merged or replaced unasked.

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
- **Payload additions** are optional fields on `ShareList.Item`: `g` (grade with its grader, "PSA 9" or "TAG Pristine 10"; never the cert number) and `b` (divider
  name); want and trade links are byte-identical to before.

### Card art and details on the tin page — `feat/tin-page-images`, 2026-12-25

The page now shows each copy as a tile in a grid under its divider (a count per divider): card
art, name, set · number, printing, grade or condition, and ×quantity. Tapping a tile opens a
larger view with the same facts. Still no prices or totals.

- **Payload additions** on `ShareList.Item`, all optional: `u` card number, `v` printing label
  (absent for regular), `a` TCGdex asset **path** (`en/swsh/swsh7/215`, never a URL), `x`
  TCGplayer product id, sent only when there is no `a`. Same art sources the app uses.
- **The page builds every image address itself** (`artURL` in `site/assets/list-render.js`):
  `https://assets.tcgdex.net/<a>/low.webp` (`high.webp` in the large view) when `a` matches a
  strict four-segment path pattern, otherwise
  `https://tcgplayer-cdn.tcgplayer.com/product/<x>_200w.jpg` (`in_800x800`) when `x` is a
  positive integer. Anything else gets a placeholder with the card name, as does an image that
  fails to load. A crafted payload can pick a card picture on those two hosts and nothing else.
- **CSP** `img-src 'self' https://assets.tcgdex.net https://tcgplayer-cdn.tcgplayer.com`;
  `connect-src` is unchanged. `referrer: no-referrer` stays, and each `<img>` also carries
  `referrerpolicy="no-referrer"`. Images are lazy-loaded. Visitors' browsers do ask those two
  hosts for the artwork, which see the visitor's IP address but not the page or the key.
- **Never the owner's photos.** Only catalog art travels; the app's own photos stay on device.
- **Older payloads** (no `u`/`v`/`a`/`x`) still render, with placeholders. A link shows art once
  the new app re-uploads it: the added fields change the bytes, so the next refresh uploads.
- **Stale scripts.** `/assets/*` is cached 7 days under fixed names, so a browser could pair the
  new page with an old `list-render.js` ("155 cards wanted" on a tin link). Scripts are now
  loaded as `?v=<hash>` URLs: `site/tests/stamp-assets.mjs` hashes `list-render.js`, stamps its
  import in `live-list.js` and `copy-record.js`, then writes `site/assets/asset-versions.js`,
  which the `/l/` and `/c/` functions use for their `<script src>`. The `/l/` shell is served
  `no-cache` so it can't pin an old version. Rerun `node tests/stamp-assets.mjs` after editing
  any of the three; `tests/asset-versions.test.mjs` fails until you do.
- **Headline** is "A tin of N cards", N the sum of quantities, the same count the app shows.

Limits and open calls for Tomas: measured 2026-12-25 with the new fields, 155 rows seal to
about 2.5 KB (realistic repeats) and at most about 7.5 KB (random, incompressible names); 3,000
rows to 42–135 KB. So the 256 KiB cap holds at least ~5,800 rows (one row per divider/condition/
printing, not per copy) and likely well over 10k; a larger tin gets "too large" — raise the cap for this kind, or
paginate. Whether market values should be an opt-in toggle is a product call (recommend: no).
The privacy policy's sharing paragraph should mention that a whole tin can now be shared.

## Deck lists — `feat/deck-boxes`, 2026-12-31

A snapshot link of kind `deck` (DECKS.md): `/l?d=…`, nothing uploaded. Each item carries the card id,
name, set name, number (`u`) and how many the deck runs (`q`). `Payload.t` is the deck's name, the
only typed text any link holds; it is cut to 60 characters and escaped on the page, and every other
kind leaves it out, so want and trade links are byte-identical to before.

A deck is shared whole or not at all: if it doesn't fit in ~1,800 characters the set names go first,
and then the app offers the text list instead.

**Order of release:** the page has to know the kind before the app makes such links (merging deploys
`site/`). **Older apps** claim `/l` links, fail to decode this kind and do nothing with it, so someone
on 1.0.8 has to open the link in a browser until they update.

## Follow-ups (not built)

- Rotate a link ("new link, old one stops working") as one action instead of stop + share.
