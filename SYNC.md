# Sync, sharing and backup — 1.0.4 design

**Status:** design 2026-08-13; **built 2026-12-23 on `feat/encrypted-sync`** (Worker + iOS client,
tested, not deployed, hidden behind a debug-only preview flag). See "Implementation" at the end.

The first version of this doc presented a trilemma — cross-platform reach, hosting
nothing, automatic sync, pick two. **Android at 1.0.4 settles it:** cross-platform is a
requirement, so hosting nothing is off the table and CloudKit is out permanently. What
follows is the design for the remaining option, and the decisions taken on 2026-08-13.

## The guarantee

> Someone with full access to the storage bucket — including the operator — cannot read
> anyone's collection.

Everything below follows from taking that literally. The consequence, stated once here
because it cannot be engineered away: **a user who loses their recovery code and all
their devices has lost their data permanently, and we cannot help them.** That must be
said in the opt-in flow and in the privacy policy, not buried.

## Why this also answers the cost question

Because the payload is end-to-end encrypted, the server can only ever hold **opaque
blobs**. Ciphertext cannot be queried, indexed or filtered. So any per-document database
bills database prices for functionality the encryption has already made unusable.

That eliminates Firestore on cost *and* on fit: a 3,000-card tin is 3,000 document reads
per full sync, against one object read for a blob. It is also the concrete answer to
"I am against firebase if the cost is too crazy" — the objection was right, for a more
fundamental reason than price.

| | R2 (chosen) | Firestore | S3 |
|---|---|---|---|
| Egress | **$0** | charged | charged |
| Pricing unit | bytes + ops | **per document** | bytes + ops + egress |
| Cost scales with | data size, write rate | **record count** | size + reads + egress |
| Already in the stack | ✅ `tin-artifacts` | partly (App Check) | ✗ |

## Architecture

Reuses what exists: the `tin-backup` Worker on `backupthetin.reyes.ai`, the `tin-artifacts`
R2 bucket, and Firebase **App Check** attestation, which the Worker already verifies
against Google's JWKS. The new build is the crypto and the merge format — not the
platform.

- **Per-device append-only segments.** Each device writes its own encrypted segments; no
  device ever overwrites another's. This is what ends the last-writer-wins data loss,
  and it needs no server-side coordination — which is just as well, because the server
  cannot read enough to coordinate anything.
- **Merge is client-side**, after decryption: per-entry ids with `modifiedAt`, tombstones
  for deletes, reconcile on pull. Periodic compaction rewrites a snapshot and drops
  superseded segments.
- **The wire format is platform-neutral** and explicitly *not* the SQLite schema, or
  Android cannot read it.

The three known failures from the backup era are all merge failures and are all fixed
here rather than carried forward: deletions need two paths; the seed-only fold must fold
*everything*, not just post-opt-in records; the no-op-write skip needs deterministic
encoding (`.sortedKeys`) to fire at all.

## Decisions taken 2026-08-13

### Keys — device key + one-time recovery code

A random 256-bit key in the iOS Keychain / Android Keystore, propagated within an
ecosystem by iCloud Keychain and Google Block Store, plus a **printable one-time recovery
code**. The code is not only for disaster: it is the mechanism for crossing ecosystems,
which 1.0.4 needs anyway the moment someone moves iPhone → Android.

Rejected: a server-wrapped key, which has the best UX and breaks the guarantee outright —
whoever holds the wrapping key can decrypt. Rejected: passphrase-only, which needs no
platform support but makes forgotten passphrases the most common support request.

Use vetted primitives — CryptoKit on iOS, Tink or libsodium on Android. AEAD with a
per-object nonce, HKDF for subkey derivation. Encrypt names and metadata too; object keys
leak structure otherwise.

### Identity — none

No accounts. The storage id is derived from the key, so the server issues no identity and
stores blobs under a meaningless label. Zero PII by construction. The cost: a deletion
request cannot be authenticated by login, so the client proves possession by signing a
challenge.

### Photos — user-owned storage, never ours

**We host no user-generated images.** Photos stay in the user's own cloud: the iCloud
container on iOS, as they already do today, and a Google Drive app folder on Android.
Only tins pass through R2.

This reverses an earlier decision (separate opt-in behind a quota) and the reason is not
cost — at the quota it was a few dollars a month. It is that **hosting user-generated
images from a user base that skews young is the one part of this design that would have
warranted legal review**, and there is no budget for one on a free app funded personally.
Removing the category is cheaper than advising on it, and it is the only item here where
"we couldn't afford advice" would not have been much of a defence.

Knock-on effects, all of them simplifications: no UGC in the privacy policy, none in the
App Store privacy labels, no image-storage quota to enforce, and no moderation question
to answer.

### …and a portable archive covers the gap

Not hosting photos would otherwise mean they never cross ecosystems. Instead the app
**exports them as a plain zip and the user decides where it goes** — another device, a
drive, their own cloud. Same category as the existing CSV export: we write a file, we
host nothing, and the legal position above is unchanged.

**The mapping already exists.** Photos are stored at
`Application Support/CardPhotos/<entryId>/<uuid>.jpg`, and `PhotoStore.needed(from:)`
already returns exactly `entryId → [filename]`. The archive is that directory plus a
manifest serialised from a function we already have — there is no new data model here.

    manifest.json   { version, exportedAt, entries: { <entryId>: [<file>, …] } }
    photos/<entryId>/<uuid>.jpg

**Import attaches by entry id, and does not guess.** Entry ids survive sync, so the clean
path is: sync the tin first, then import the archive on the second device and the ids line
up. Where an id has no match — a tin built independently, an entry deleted since export —
the photos are held aside and reported, **not** fuzzy-matched on card + condition + grade.
Several copies of one card are common, and a photo silently attached to the wrong copy is
worse than one that arrives unattached.

**No new dependency.** `NSFileCoordinator(readingItemAt:options:.forUploading)` zips a
directory on iOS; `java.util.zip` is standard on Android. GzipSwift is already in the
project and is *not* a zip library — don't reach for it here. Photos are downscaled on
save, so archives stay modest, but the write should stream rather than build in memory.

**This replaces the Google Drive app-folder integration**, which is no longer needed on
either side: the system share sheet and Android's storage-access framework already put the
file wherever the user wants, without an SDK.

⚠️ **The reopening condition, stated precisely.** "Store the zip in the cloud" is fine when
*the user's* cloud is meant. If it ever means *our* storage, we are hosting
user-generated images again and the legal-review question from the Legal section reopens
with it. The distinction is who chose the destination, not whether the bytes are
encrypted.

### Residency — EU-jurisdiction bucket from day one

R2 supports jurisdiction-pinned buckets. Chosen now rather than later because migrating
objects after launch is real work and this is the cleanest answer when an EU user asks
where their data lives. Slightly higher latency for non-EU users, accepted.

### Write frequency — debounced

Sync-on-every-change is what makes these systems expensive. Coalesce and flush on a timer
and on background, not per keystroke. This is the single biggest lever on the bill, and it
costs no user-facing promise — per `DESIGN.md §6`, nothing may promise speed anyway.

## Cost model

**Verify against current published pricing before committing.** The shape is the reliable
part: R2 bills bytes and operations with zero egress, so **the bill tracks write frequency,
not user count.**

Assumptions: ~500 KB ciphertext per tin, photos excluded, debounced writes.

| Users | Storage | Est. monthly |
|---|---|---|
| 10k | ~5 GB (inside free tier) | **~$2–5** |
| 100k | ~50 GB | **~$25–70** |

The 100k spread is almost entirely write frequency. Photos are absent from this table by
design, not omission — they never reach our storage at all, so the largest and
fastest-growing payload is simply not on the bill.

### The real cost risk is abuse, not growth

Without accounts, nothing inherently stops scripted uploads running up the bill. App Check
is already enforced in the Worker; it needs per-id storage quota, an object-size cap, and
rate limiting. **This is the difference between a predictable bill and an unbounded one**,
and it should ship with the first byte of sync, not after.

## Legal — scoped to stay self-serviceable

**Constraint, 2026-08-13: there is no budget for legal review.** This is a free app funded
out of pocket with zero donors, so the design is shaped to stay inside what a solo
developer can responsibly self-serve, rather than shaped first and reviewed after.

What that actually requires is separating the obligations that need advice from the ones
that don't:

| | Needs a lawyer? |
|---|---|
| Cloudflare DPA | No — click-through, not negotiated |
| EU-jurisdiction bucket | No — a config flag |
| Privacy policy for no-accounts, ciphertext-only | No — the less held, the more it is genuinely boilerplate |
| **Hosting user-generated images from a young user base** | **Yes — so it was removed** |

Dropping cloud photo hosting (above) is what takes this from "should be reviewed" to
"self-serviceable". What remains is ciphertext we cannot read, under ids that map to no
person, in a chosen region, with a deletion path.

This is not a certification that no advice is needed — it is a deliberate narrowing of the
surface so the remaining obligations are the ordinary kind. Encryption at rest does **not**
remove GDPR obligations: pseudonymous ciphertext is still personal data. What changes:

- **Lawful basis** becomes consent, which the opt-in design supports directly.
- **A Cloudflare DPA** is required, as they become a processor.
- **Deletion** must be a real path: an in-app "delete my cloud data", plus a documented
  route for a request arriving by email against an opaque id.
- **Residency** is answered by the EU bucket above.

### The privacy policy is not updated yet, deliberately

`site/privacy/index.html` needs edits to **What we collect**, **What we don't collect**
(which currently claims more than will remain true), **Third-party services** (Cloudflare
R2 joins it as a processor), and **Data deletion**.

**Children** needs re-reading but probably not rewriting: with photos staying in
user-owned storage, no account, and no readable content, this feature adds no
child-specific collection. Had we hosted the images, that section — and the App Store
privacy labels — would have needed real work.

Those edits should land **with the feature, not before it**. Publishing a policy that
describes collection which is not yet happening is its own inaccuracy.

## Still open

1. The recovery-code format and exactly where it is shown — once at opt-in is decided;
   whether it can be re-displayed later is not.
2. Quota numbers: per-id storage cap, object-size cap, rate limit. These are abuse
   controls now, not photo controls.
3. ~~Whether sharing rides this transport at 1.0.4 or stays on the existing share-link
   surface.~~ **Closed 2026-12-07:** neither — living share links shipped on their own small
   transport (per-link key in the fragment, ciphertext on an EU bucket, lifecycle expiry). See
   SHARING.md.
4. Whether the photo archive is also the *within-ecosystem* mechanism on Android, or
   whether Android additionally mirrors photos to a Drive app folder the way iOS already
   uses its iCloud container. The archive alone is the smaller answer and probably enough.

**Closed:** whether legal review is warranted. There is no budget for it, so the design
was narrowed until the answer is no — see the Legal section. If a later change puts
user-generated content back on our storage, that question reopens with it, and this is the
line to cite.

## Implementation — 2026-12-23 (`feat/encrypted-sync`, off `main`)

Nothing is deployed and no Cloudflare resource exists. The Worker answers 503 on `/sync/*` until the
bucket is bound, and the iOS Settings section appears only in debug builds with
`defaults write ai.reyes.thetin syncPreview -bool YES` (or the same key set in the debugger).

### Server — `workers/tin-backup/src/sync.ts`

| Route | Auth | What |
|---|---|---|
| `GET /sync/<space>` | `X-Sync-Auth` | list `{name,size,etag,uploaded}` |
| `GET /sync/<space>/o/<name>` | `X-Sync-Auth` | one ciphertext object |
| `PUT /sync/<space>/o/<name>` | `X-Sync-Auth` + App Check | `seg/<dev>/<seq10>` append-only (409 if it exists), `snap/<dev>` overwritable |
| `DELETE /sync/<space>/o/<name>` | `X-Sync-Auth` | drop a compacted segment |
| `DELETE /sync/<space>` | `X-Sync-Auth` | wipe the space — "Delete synced data" and the GDPR path |

`space` and `auth` are HKDF outputs of the root key; the first write pins SHA-256(auth) in a
`sync/<space>/owner` marker. Deletes and reads need no App Check (forgetting must not depend on
Firebase). Quotas: segment 512 KiB, snapshot 4 MiB, space 32 MiB / 500 objects; rate limits
30 writes/min/IP, 20 writes/min/space, 120 reads/min/space. **These numbers are first guesses** —
"Still open" 2. 10 Worker tests.

### Client — `ios/TheTin/Sources/Sync/`

- `SyncCrypto.swift` — HKDF subkeys, AES-256-GCM with AAD bound to the object's name (the server
  can't swap or replay blobs between slots), and the recovery code: root key + 2-byte SHA-256
  checksum in Crockford base32, 55 symbols in 11 groups of 5, forgiving of case, spaces, O/0, I/L/1.
- `SyncFormat.swift` — the platform-neutral wire format: records keyed `(kind, id)` for groups,
  entries, sealed, wants and collected sets; each version stamped with a hybrid logical clock;
  tombstones for deletes; last-writer-wins per record. Values are JSON with sorted keys and dates as
  epoch milliseconds, so Android can read them and the hash of "nothing changed" is stable.
- `SyncEngine.swift` — one run = diff the tin against a shadow of hashes (so no model needed a
  `modifiedAt` and no repository mutation was hooked) → pull unseen objects → push one segment →
  apply the merge unless the tin changed mid-run → compact past 20 own segments into a snapshot.
- `SyncLocal.swift` — the repositories ⇄ records; writes through `replaceAll` / `wants.save` /
  `setGoals.replaceAll`, only for stores that changed, keeping on-device order. A record this build
  can't decode keeps the local copy instead of dropping the card.
- `SyncService.swift` — enable / join / turn off / delete, 30 s debounce after edits, a run on
  foreground, root key in a **synchronizable** Keychain item (iCloud Keychain carries it between
  Apple devices). "Turn Off on This Device" leaves that item alone, because deleting it would delete
  it on every device; it writes a marker file beside the sync state instead. Only "Delete Synced
  Data" removes the key. 22 iOS tests, including two real repository-backed tins converging.

Photos are not synced (decided above). The iCloud backup keeps running unchanged alongside.

### Decisions for Tomas (built with the recommended option; each is small to change)

1. **What the server can see.** Built: the number of installs in a space, each one's write times and
   object sizes, and the client IP as a rate-limit key only. Alternatives: pad objects to size
   buckets (hides tin size, costs bytes), or one shared device label (hides install count, but then
   devices must coordinate seq numbers through the server). *Recommend as built* — none of it says
   anything about cards.
2. **Pairing a second device.** Built: iCloud Keychain carries the key between Apple devices with no
   step at all; anything else types the recovery code. Alternatives: show the code as a QR on the
   old device for the new one to scan (nicer, a day of UI), or a short-lived rendezvous code through
   the Worker (needs a new endpoint and a PAKE to stay end-to-end). *Recommend adding the QR later.*
3. **Lost key.** As SYNC.md already says: lost code + all devices = gone. Built: the code is shown at
   setup and can be shown again from Settings on any device that holds the key (that's "Still open"
   1 — *recommend keeping re-display*: a code you can re-check is a code people actually keep).
4. **Conflicts between devices.** Built: last writer wins **per record** by hybrid logical clock; an
   edit made after seeing another device's change always wins over it, even with a slow clock;
   a delete and a concurrent edit of the same card resolve by whichever was later. A device joining
   with cards of its own **merges** them in (it never wipes either side). Alternative: field-level
   merge (two devices editing different fields of one card both survive). *Recommend as built* until
   someone reports a real lost edit; the format can add it later without a version bump.

### Printable recovery page (2026-12-24, Tomas: "have it be a QR code restore as well that someone can print out")

- **Where:** the recovery code sheet (shown when sync is turned on, and from Settings → Sync →
  Show Recovery Code) has **Print or Save a Recovery Page**: one Letter page with the code as a QR,
  the same code typed out, the date, how to restore, and "Anyone holding this page can open your
  synced tin." It goes to the share sheet (Print, Save to Files, AirDrop). The temporary PDF is
  written with complete file protection and deleted when the share sheet closes.
- **Restoring:** Join With a Recovery Code is now a sheet: type the code, or **Scan Recovery
  Page**, which uses the label scanner (`QRScannerView`). A card label, another app's QR and a
  damaged code each get their own message, and the camera keeps reading.
- **The QR is `TINSYNC:1:<the typed code>`, not a link.** The phone's own camera shows it as text
  and sends it nowhere. Error correction Q (25%). `RecoveryQR` reads it; `RecoveryQRTests`
  renders the page, finds the QR in the image and gets the same key back.
- **Privacy policy:** unchanged. The printed page is the recovery code on paper; the policy
  already says the key is held only by the person's devices and their recovery code.



1. `npx wrangler r2 bucket create tin-sync --jurisdiction eu`, then uncomment the `SYNC` binding in
   `workers/tin-backup/wrangler.jsonc`, then deploy.
2. A lifecycle rule for abandoned spaces (e.g. delete objects untouched for 400 days) — not built,
   because a device that never edits never rewrites its snapshot, so "untouched" needs a periodic
   refresh first, like share links' 60-day re-upload.
3. The privacy-policy edits listed above, landing with the feature.
4. Confirm the quota and rate-limit numbers, and the recovery-code format.

### What I could not check

- No real Worker or R2: the client was tested against an in-memory server that mirrors the Worker's
  rules, and the Worker against an in-memory R2. Both sides were never run against each other.
- No second real device, no iCloud Keychain propagation, no Android.
- Tombstones are kept forever (small, but unbounded); garbage-collecting them needs every device to
  have seen them, which this design cannot know. Fine for years at collection sizes; noted.
