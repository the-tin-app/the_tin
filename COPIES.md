# Physical copies — where each card is, what happened to it, and which one it is

**Status:** design + first build, 2026-12-23, branch `feat/physical-copies` (off `main` 9f89a6b).
Nothing pushed. Requested by Tomas on 2026-12-23. Open decisions for him are marked **[Tomas]**.

The Tin records cards *at rest* well: card, printing, condition, grade, cost. It records almost
nothing about the **physical object**: which binder pocket it sits in, that it went to PSA last
month, that it came back a 9 in a slab and now lives in the display case, or that it was pulled
from the Evolving Skies box opened at Christmas. Every feature in this round hangs off that one
missing idea, so it is designed first:

| Feature (Tomas's words) | Needs from the copy record |
|---|---|
| "SEE where it is in the binder… spot a card that isn't logged" | a **place** (binder + page + pocket, display case, storage, away) |
| "shipped and got graded and now is in a hard case" | **events** (sent → returned) and a place that changes |
| TAG cards, "who graded a card" | **grader**, grader's own label, cert number |
| "an ID number… it says *it is THIS card*" | an optional **copy ID** |
| Card stories | a **note** per copy |
| Grading tracker | events + fee + the Grade It prediction at send time |
| Opening log | an acquisition link from the pulled copy to the opened sealed product |
| Show mode, smart dividers, Dex sort, grading tips | nothing new on the copy; read what's there |

## 1. The model — extend `CollectionEntry`, don't add a second table

**Decision (mine, reversible):** a physical copy is a `CollectionEntry` with `qty == 1`. The new
facts are **optional fields on the entry**, not a parallel "copies" store keyed by entry id.

Why: the entry already *is* the per-copy record whenever it matters. `hasAcquisitionDetail` keeps a
priced, photographed or measured copy as its own row and never folds it into a ×2; the trade list
already splits stacks into single copies. Adding fields there means backup, CSV, undo, the
encrypted-sync record and bulk edit carry them **with no new plumbing**, and a second store would
need every one of those paths taught to keep two files consistent.

New fields, all real `Optional`s (the `forTrade` / `acquiredVia` decode rule — a defaulted
non-optional makes old `collection.json` files fail to decode):

```swift
var place: PlaceRef?        // where it physically is: placeId + optional page/pocket
var grader: String?         // GradingCompany rawValue: psa, bgs, cgc, sgc, tag, other. nil + grade = PSA (legacy)
var gradeLabel: String?     // the grader's own words: "9.5", "Pristine 10", "TAG 972"
var certNumber: String?     // the slab's cert number
var note: String?           // the card's story
var copyId: String?         // optional "THIS card" ID, see §4
var events: [CopyEvent]?    // dated history: sent for grading, returned, moved, opened-from
var openedFrom: String?     // SealedEntry id this copy was pulled from (opening log)
```

`hasAcquisitionDetail` gains `place` (with a pocket), `certNumber`, `note`, `copyId`, `events` and
`openedFrom`: each is a fact about ONE physical card, so a copy carrying one must never be folded
into a stack. A place **without** a pocket ("in storage box 2") is a property of the whole stack
and does not split it — the same reasoning that keeps `acquiredVia` out of that gate.

`grade` keeps its meaning — a 1–10 number stored as `psa1…psa10` — so every price ladder,
GradingROI and widget keeps working. `grader` says whose scale it is; nil on a graded row means PSA,
which is what every row written before this says.

### Places

```swift
struct Place { id, name, kind: binder | display | storage | grading | other,
               shape: BinderShape?   // binders only: pockets per page (reuses the lens's type)
               pages: Int?, sortOrder, createdAt }
struct PlaceRef { placeId: String; page: Int?; pocket: Int? }   // pocket = row-major index on the page
```

Stored in `collection.json` beside groups, entries and sealed (`places: [Place]?`, optional for old
files), so iCloud backup restores it and sync carries it. **Places are not dividers.** A divider is
how you think about cards ("Grails"); a place is where the cardboard is. They often coincide, so a
divider may name a default place — new cards filed into "Binder 1" get that place — **[Tomas 1]**.

"Away" is a place kind (`grading`), so a card at PSA shows up there, not in its old pocket.

### Events

```swift
struct CopyEvent { kind: sentForGrading | returnedFromGrading | moved | note,
                   at: Date, grader: String?, feeUsd: Double?, predicted: String?, result: String? }
```

Append-only per copy. The grading tracker is just "copies whose last grading event is
`sentForGrading`"; returning records the grade **and** compares it with `predicted` (what Grade It
said at send time) — Tomas's "see if Grade It guessed right".

## 2. Places and the binder check — the first build

**See it:** a binder place renders as pages of pockets (the lens's grid), each pocket showing the
copy the app thinks is there, or empty. A display case renders as its one grid (1.0.9, see "Display
cases"); storage renders as a list.

**Check it against the real binder:** photograph a page with the existing binder-lens capture
(it already identifies every pocket on a page and is read-only today). Compare pocket by pocket:

| Photo shows | App says | Result |
|---|---|---|
| card X | X here | ✓ |
| card X | nothing here | **Not logged** — one tap adds it, placed in this pocket |
| card X | Y here | **Mismatch** — move, swap, or fix the record |
| empty | X here | **Missing** — moved? sent off? sold? |

Nothing changes without a tap; this is a report, not a sync. This is the answer to "sometimes I buy
cards and forget to add them but file them into my binders".

## 3. Graders, TAG, and the grading tracker

`GradingCompany`: PSA, BGS (Beckett), CGC, SGC, TAG, ACE, Other (ACE added 2026-12-26; a build before it reads `ace` as Other and keeps the string). TAG's scale is a 1–10 grade plus a
1000-point score, so a TAG slab stores `grade` (the 1–10) and `gradeLabel` ("Pristine 10 · 994").

**Prices for non-PSA slabs — [Tomas 2].** `price_latest` has PSA columns only, so until 2026-12-26 a
BGS/CGC/TAG slab was valued as a raw Near Mint copy. The nightly job now writes **`graded_price`**
to every download (`parseGradedPrices`):

| column | meaning |
|---|---|
| `grade` | company + grade, PPT's key: `tag10`, `cgc9_5`, `psa8_5`. Whole PSA grades stay in `price_latest`. |
| `label` | `''` = the grade as a whole. For a 10, also `pristine`, `gemMint`, `perfect`, `blackLabel` where PPT splits them. |
| `usd` | the same PPT figure the PSA columns get. Never written without a sale behind it. |
| `sales_count`, `last_sale` | how many sales, and the newest dated one (NULL when unknown). |

Rules for the app — **built in 1.0.8** (`CollectionEntry.slabPrice(in:)`, `SlabPrices.swift`; `GroupStats` asks it first):

- **Own grade or nothing.** A slab takes its company's price for its exact grade, half grades
  included. A missing 9.5 never borrows the 9 or the 10, and no company borrows PSA's. With no price
  it stays at raw NM, as before, and the form says so.
- **Which row.** The number comes from `gradeLabel` when it names one within half a grade of `grade`
  ("9.5"), else from `grade`. At 10, "Black Label", "Perfect" and "Pristine" in `gradeLabel` pick
  that tier; "Gem Mint" picks `gemMint`, else the whole 10. `cgc10`, `sgc10` and `tag10` as a whole
  include Pristine sales; `bgs10` excludes Black Label.
- **Premium tiers — Tomas's call, 2026-12-26:** a Pristine, Perfect or Black Label 10 whose tier
  has no price of its own uses that company's ordinary 10, said on the card and in the form ("CGC 10
  price, no Pristine sales yet"). With neither, raw NM.
- **PSA.** Whole grades stay on `price_latest`'s columns, unchanged. A PSA half grade takes its
  `psa8_5` row; with none it prices as PSA always has (the whole grade below it).
- **"Other"** has no prices and stays at raw NM.
- **Main printing only.** The prices are for the card's main printing. A copy whose `variant` doesn't
  match `rawPrinting` stays at raw NM. A copy with no printing recorded, or a card whose
  `rawPrinting` is unknown, counts as the main printing. (PSA's whole grades don't check this.)
- **Real prices can be lower than raw.** A TAG 7 that sells under a raw NM copy shows that price, as
  a PSA 7 already does.
- **Old prices are kept and dated.** Show "last sale Mar 2025" when `last_sale` is over 90 days old.
- **No change arrows** for these slabs: `price_delta` has PSA grades only. A slab valued at raw NM
  shows the raw NM copy's change. (Before this, a TAG 9 showed the PSA 9 change beside a raw price,
  in Movers too.)
- **Euros.** These are US-dollar prices: in euro mode they are converted and marked "≈".
- **Old catalogs, old apps.** No table reads as no price, so the raw NM rule applies. Apps before
  1.0.8 never read the table.

## 4. Copy IDs — "it is THIS card" — optional, on the phone

Off by default (Settings → "Copy IDs"). When on, a copy gets an ID the first time a label is
printed for it: **`TT-` + 8 Crockford base32 characters** (40 random bits, e.g. `TT-7K3M-Q9XD`).
Generated on the phone, unique in practice across all users without coordination (a 1-in-a-trillion
collision per pair, which matters only if IDs are ever looked up publicly).

The label's QR gains **`i=<copyId>`** — a new letter, per `LabelPayload` rule 3 — and the
printed text says "Owner's ID · NM · Pulled 2026-12-25", and the condition line reads
**"Condition (owner's opinion)"**: it is never worded like a grading company's cert. A scanned label
whose ID this phone knows opens that exact copy; any other phone opens the card, as today.

### Tomas's storage worry, answered

Kept on the phone, an ID costs **nothing** to store: it is ~15 bytes on an entry that already
exists, inside the encrypted backup and sync. No database, nothing to cache.

Whether *other* people can see a copy's record — **decided by Tomas (2026-12-23): "Only if I
publish it."** Built as **per-card publishing**:

- **Off by default, chosen per card, undoable.** Nothing leaves the phone until the owner taps
  Publish on that copy. Unpublish deletes the server copy (`DELETE /copy/<id>`, no App Check, so it
  works even when attestation doesn't).
- **No reprint.** When an ID is issued, a *record link* is minted with it (`CopyLink`: 16-byte
  object id, 32-byte key, write secret). Every label of that copy carries `i=<copyId>` and the
  fragment `#r=<id>.<key>`. Unpublished, `/copy/<id>` is a 404 and the scan shows the ordinary card
  page. Publishing uploads to that same id, so a sticker printed months earlier starts showing the
  record; unpublishing turns it back into an ordinary card page.
- **Only label holders can read it.** The record is AES-256-GCM sealed under the key in the
  fragment (never sent to any server) with AAD `thetin-copy-v1:<id>` — the living-share construction
  with its own AAD. The server holds ciphertext under a random id; typing a copy ID finds nothing.
  **Decided by Tomas (2026-12-23): "Label is enough."** No lookup by typed ID: the label (or its
  link) is the only way in.
- **Transport.** SHARING.md's living-share route fits, but its 90-day expiry doesn't. `/copy/` is
  the same handler (`handleShare`) under its own prefix with a **400-day** lifetime
  (`COPY_TTL_DAYS`); the app re-uploads an unchanged record after 300 days. One R2 object per
  *published* card (~300 bytes), so cost tracks what owners choose to publish, not collection size.
- **Published fields** (`CopyRecord`, mirrored by `site/assets/copy-record.js`): copy ID, card id,
  name, set, printing, condition (labelled the owner's opinion), grade, grader, the grader's own
  label, cert number (with "check this number on PSA's website"), how it was got
  (pulled/bought/traded/gift), the sealed product it was pulled from, date acquired, condition when
  acquired, date published, and the **history**: acquired (date, how, condition), sent for grading
  (date, grader, condition sent as), graded (date, grader, grade, grader's label), condition
  changes (date, new condition). The page heads it "History, as recorded by the owner" and says
  The Tin doesn't check it.
- **Never published:** where it is kept (a public page locating a valuable card is a burglary aid),
  price paid, who it came from, private notes, the free-text details of a hand-written acquisition,
  moves, photos, sale details, event fees, Grade It's guess. **[Tomas 3c]** — change the list if
  you want any of these the other way.
- **Preview before publishing.** Turning Publish on opens the page as a stranger will read it, with
  the never-shown list under it; nothing is uploaded until **Publish** is pressed there. Once
  published, "See the public page" shows it again. Editing the card or its history re-uploads.
- **In the app, too.** Someone with The Tin who scans a published label (system Camera or either
  in-app scanner) gets the card page with the owner's record over it (`AppModel.openLabel`). A
  label for a copy in your own tin just opens it. The record must name the scanned card and copy
  ID, or it isn't shown.
- **One wording, two readers.** `CopyRecordText` (app) and `copy-record.js` (web) are checked
  against the same fixture, `site/tests/fixtures/copy-record-story.json`, which also carries a blob
  sealed by node that the Swift tests open with CryptoKit.

### Going live — what it needs (nothing here has been done)

1. Deploy `workers/tin-backup` with the `/copy` route to `<TIN_BACKUP_WORKER>`.
2. An R2 lifecycle rule on `<TIN_BACKUP_BUCKET>` deleting `copy/` objects after 400 days (the
   Worker already 404s them past that; the rule is what frees the storage).
3. Deploy the site (`copy-record.js`, the `/c/` record section and its CSP). If the Worker isn't at
   the default origin, set `SHARE_API=<WORKER_ORIGIN>` for the Pages project.
4. An app build with this branch. Labels printed with a copy ID before then already carry the
   record link, so they need no reprint.
5. Re-read the never-published list (3c).

### A record's lifetime

- **Kept alive:** on launch and every foreground, any published record older than 300 days is
  re-uploaded (`refreshDuePublishedCopies`), sold cards included, so the 400-day expiry only ever
  claims a record whose phone is gone.
- **Sold:** stays up ("Leave it up"). The Gone list's swipe has **Unpublish** — the only place a
  sold row can be taken down.
- **Deleted:** a published card's record is taken down *before* the row is removed, because the
  write secret goes with the row. If the take-down fails, nothing is removed and the app says why.

### Trying it with a real card

Edit screen → Story → History → **Add a past event**: "Acquired" with its date, how and condition
(the details line stays on the phone); "Sent for grading" and "Back from grading" with their dates,
grader and grade. Fill in the Slab section (grader, label, cert). Print its label. Then Copy ID →
Publish → check the preview → Publish. Scan the label with another phone (or open the link in a
private browser window): the record and history show. Turn Publish off and scan again: the
ordinary card page.

## 5. The rest of the round

- **Dex sort** — `TinSort.dex`: National Dex number, then set order; a "By Pokémon" view groups
  the tin under each Pokémon with its distinct cards. Uses `CatalogStore.dexIds(forCards:)`.
  Multi-Pokémon cards (Tag Teams) sort under their lowest number. Trainers and energy sort last.
- **Card stories** — the `note` field, shown on the card screen; a yearly recap (cards added,
  pulled, graded, the oldest and the most noted) generated on the phone.
- **Smart dividers** — a divider with a saved rule instead of members (`TinFilter` + price floor +
  set/rarity), evaluated live. Never moves a card; a card can be in a smart divider and a real one.
- **Show mode** — scan a stack at a table; pick 70/80/90% of market; running total against a cash
  budget. Nothing is written until "Bought these", which files them with that price paid.
- **Scan tray** — Edit on a row (`TrayCardEditor`) changes a wrong card, sets a count, or records a
  slab (grade, grader, the grader's label, cert). `ScanDraft.entry()` is the copy it will be filed
  as, and the tray and Show mode price that copy. A slab, or a card whose centering was measured, is
  one card, so its count is 1. In Show mode and on the trade table a slab with no price for its grade
  has no price and isn't counted; the tray and the tin estimate it at raw Near Mint (§3). The four
  slab fields are in the tray's own file on this phone, absent for a raw card.
- **Opening log** — "Open this box" on a sealed product: scan the pulls; each becomes a copy with
  `acquiredVia: pulled`, `openedFrom` the box, and cost = box price ÷ pulls (**[Tomas 4]**: or
  zero-cost pulls with the cost kept on the opening). Shows cost vs. pulled value.
- **Grading tips and graph explainers** — short, sourced notes on the Grade It and graph screens.
  Tomas's points are written as **his view**, not as fact; each card's own population data is shown
  in preference to any general claim. See §6.

## 6. Grading tips — what is sourced and what isn't

| Tip | Source | Status |
|---|---|---|
| PSA 10 needs about 55/45 front, 75/25 back centering | PSA grading standards page | sourced (per the earlier session; re-check wording before shipping) |
| TAG Gem Mint 10 = 950–989, Pristine 10 = 990–1000 | TAG's grading scale page | sourced (same caveat) |
| Modern PSA 10 rates ~34–61%, 1999–2003 ~9–10% | Cardex, citing PSA population | third-party; show the card's own pop instead where we have it |
| "PSA is hard to get 7+ on these days" | Tomas | unsourced — and it conflicts with the modern-rate figures above; **[Tomas 5]** reword or drop |
| "Modern cards tend to score well; 9 vs 10 is usually centering" | Tomas | consistent with the centering standard; label as a rule of thumb |
| "Vintage tends to score low; PSA is more subjective" | Tomas | partly supported by the vintage rates; "more subjective" unsourced — present as opinion or drop |

The app already measures centering (`Centering`), so "check centering if you really want a 10" can
be concrete: the tip links to the card's own centering reading.

## 7. Sync, backup, CSV — compatibility

- **Old files load:** every new field is optional; `places` is optional in the file. Tests pin a
  pre-change `collection.json` and backup decoding unchanged.
- **Backup:** the snapshot is the same Codable models, so places and new fields ride along. Add
  `places` to `BackupSnapshot` as v5 (optional, nil = leave local places alone — the `sealed` rule).
- **Encrypted sync (`feat/encrypted-sync`):** entry fields travel inside the entry record with no
  change. Places need a new record kind `place`. ⚠️ That branch's `SyncKind` decodes strictly, so a
  build that doesn't know `place` would fail a whole segment. **Before sync ships, make unknown
  kinds decode as opaque and pass through** — a small change on that branch, not made here because
  the branches are being kept as they are.
- **CSV:** built in 1.0.9 for the slab: `grader`, `grade_label`, `cert_number`, `grading_fee` and
  `grading_fee_typed` at the end, read back by name. An older app ignores them. Place, note, copy ID
  and history are not in the file; the backup carries those.

## Built (2026-12-23, this branch)

| Step | Where |
|---|---|
| Places, binder check | Tin → More → Places; `PlacesView`, `BinderCheck` (compares the latest binder-lens scan, kept a day) |
| Graders, slabs, grading tracker | edit screen "Slab" section; Tin → More → Grading tracker; `GradingTracker` |
| Each card's history | edit screen → History; `CopyHistory` writes moves and condition changes on save, `CopyTimeline` reads it |
| Copy IDs, labels, publishing | Settings → Card labels; edit screen "Copy ID"; `CopyPublishing`, `/copy/<id>`, `site/assets/copy-record.js` |
| Dex sort | `TinSort.dex` |
| Card stories, smart dividers, default place | edit screen "Story"; Tin → More → Card stories / New smart divider; divider menu → Divider settings |
| Show mode, opening log | scan tray → More; `ShowMath`, `OpeningLog`, `SealedEntry.openedAt` |
| Grading tips, graph explainers | card screen; `GradingTips` |

**History** (Tomas, 2026-12-23: "pulled on X date in Y condition, kept until A date, then sent for
grading and got a X grade by ABC company"). Built from what's stored: the acquisition (date, how,
the box it came from, and the condition *at the time* — the first recorded condition change's
"before", else today's), then dated events. Moves and condition changes are written automatically
when an edit is saved; sending and returning from grading come from the tracker; anything else can
be added or corrected by hand. Unknown dates stay blank — a pull is never dated by when it was typed
in. Single cards only: a ×3 row is three cards on one record. A published record shows grading
sends and results and condition changes, opened by when and how it was got; never moves, notes,
fees, prices or sales. A hand-written acquisition has a "How" choice that is published and a
details line that never is.

## Binders from dividers (2026-12-24, Tomas: "Build both")

Answer to "how do I turn an existing divider into a binder that I can organize and map?"

- **Divider → "Put these cards in a binder…"** (`BinderFill`, `BinderFillSheet`): pick a binder or
  make one (named after the divider, 3 × 3 by default), choose the order (set order oldest first by
  default; set newest, Pokédex, A to Z, newest, value), the start page, and two switches —
  **One pocket per copy** (on: a ×3 takes three pockets and splits into single copies) and **Also
  move cards kept somewhere else** (off: a card already in another binder or place stays). Cards
  already in a pocket of this binder never move. "See the pages" previews every page. Optionally
  the binder becomes the divider's home for new cards.
- **Binder check files what you own** (`BinderCheck.fileOwned`): a photographed pocket showing a
  card you own but haven't put in a pocket offers **File your copy here**; **File all** does every
  one where it can't matter which copy; where copies differ (printing, condition, grade, a copy ID
  or history, or where they're kept) it asks which. **Add it** remains for cards not in the tin.
- **A pocket that holds another card than the record** (1.0.9) offers **"B is here now"**: your copy of
  B goes in and A comes out, in one change (`BinderCheck.replace`). With no loose copy of B it says so,
  and offers to add one or to move the one recorded in another pocket, since two cards that changed
  places look exactly like this.
- **Set place on many cards** (1.0.9): ticked cards → Actions → "Set place…" (`BulkPlace`,
  `BulkPlaceSheet`). The edit form's "Where it is" for all of them in one write. In a binder each copy
  gets the next empty pocket unless that's switched off; a pocket planned for a card waits for it.
- **Rules for all of these:** a pocket holding a card is never filled again; a stack split shares out its
  price paid and grading fee so totals don't move; one write, one **Undo** (removes split-off
  copies, restores every card and the divider's home). The check sheet carries its own Undo.

## Digital binders (2026-12-31, 1.0.9, issue #196)

A binder can say which card belongs in every pocket, so a page shows what you have and what is
still missing. It replaces the unmerged August build (PR #194), which laid out one divider as one
binder and kept its own file.

- **One kind of binder.** A digital binder is a `Place` of kind `binder` with four more optional
  fields: `plan` (`PocketPlan`: one `PlannedCard` or nothing per pocket, front to back), `cover`
  (`BinderCover`), `pages` (pages asked for beyond the last used one) and `digital`. So a binder
  from 1.0.8 opens in the same screen and can be given a plan, and there is one idea of a pocket.
- **`digital: true` = only in the app.** Nothing is ever recorded as kept there, so it isn't offered
  where a card's real place is chosen (`[Place].physical`) and isn't under Places. "I keep cards in
  this binder" turns it into a real one, where copies can be filed.
- **Owned is worked out, never stored** (`BinderPages.pockets`). A copy recorded in the pocket wins;
  else any copy you own that fits, each copy once per binder. Every binder asks separately, so one
  card can be in as many as you like. A pocket naming a printing takes only that printing.
- **The plan is one flat list,** so changing the page size re-flows cards and never drops one.
  "Push along" moves cards up to the next empty pocket. It is not offered once copies are filed in
  the pockets it would move.
- **Covers:** one of the divider colors, any card's art, or the owner's photo (`PhotoStore`, under the
  binder's id: on the device and in their iCloud, never in sync or a link).
- **Filled from** whole sets (several at once, reverse holos optional), every card of a Pokémon, a
  divider, or by hand.
- **Lists** (`BinderList`): name, page size, cover color, cards and pockets. Never which cards the
  owner has. Shared as a living link (SHARING.md, one per binder) or a CSV; added from a link, a
  file, or pasted lines. A binder with no plan is shared as the cards filed in it.
- **Backup and sync:** no new version or record kind. The fields ride inside `places` (backup v5) and
  the `place` record. 1.0.8 ignores them and hands them back through sync; a backup written by
  1.0.8 doesn't have them.
- **Decoding is lenient** in every new type: places load with the whole tin, so a bad value costs a
  pocket, never the file.

**Tapping a pocket:** one with a card of yours opens the card; an empty one, or a card you still need,
opens the pocket. For a card you have, the pocket is under touch and hold, and in VoiceOver's actions
(`PocketButton`, the same in a display case).

## Display cases (2026-12-31, 1.0.9)

Tomas: "I also want display cases to be able to be visualized, just Row x Column with cards you want
to put there, basically a binder with just one page as a row x column."

- **Nothing new is stored.** A display case is still a `Place` of kind `display`. It now uses the two
  fields a binder has: `shape` (1 to 10 rows and columns, `DisplayCase.range`; a binder page stays at
  2 to 5, what the lens can photograph) and `plan`. A copy in it is `PlaceRef(page: 0, pocket:)`.
- **Its own screen, a binder's sheets:** the case opens in `DisplayCaseRoom` with every other case
  (DESIGN.md, "The four objects"). The pocket sheet and "which copy fits here" are the binder's
  (`BinderPages`). The word is **spot**, not pocket, and it's named by column and row. No pages, cover,
  push along, sharing or lens check. It is always a real place, never only in the app.
- **Resizing keeps every card's column and row** (`DisplayCase.resized`), where a binder re-flows: a
  column added to the real case moves nothing. Spot numbers count across, so the copies in it are
  renumbered in the same save. The editor won't go smaller than the cards in it.
- **A case from 1.0.8** has cards and no grid. It opens as an empty 3 × 3 with every card listed under
  "here without a spot"; one tap puts them in the empty spots (`DisplayCase.fill`), with Undo.
- **Going back to 1.0.8:** it lists the cards as before. As with binders, its first save drops the
  plan; editing a copy there keeps it in the case but forgets its spot.
- **Where:** the Tin tab, on their own shelf under the binders, and Tin → More → Places.

## Questions after a card is added (2026-12-31, 1.0.9)

Tomas asked for two: "it was on your wishlist, do you want to remove it from your wishlist?" and "You
have this card … to go into binder A page 3 column A row B, is that where you put it?"

- **One sheet for everything just added** (`AddedCardPrompt`, `AddedCardQuestions`), never a popup per
  card. It waits until 0.7 s after the last card and until no other sheet is open, so filing a tray of
  scans asks once, when the tray closes. Not answering changes nothing, and it isn't asked again.
- **What counts as added** is `CollectionModel.onAcquired`: not CSV import, restore, sync or undo.
- **Wishlist:** asked by default. The wishlist's sort menu has "When I add a card to my tin": Ask me,
  Remove it (what the switch in the first 1.0.9 test build did) or Keep it.
- **Planned pocket:** asked when a real binder or display case plans the card, the printing fits, and
  no card is recorded in that pocket. A pocket naming the printing is suggested before one that takes
  any; with several free, the sheet lets you pick. Each copy gets its own pocket. Not asked when the
  form already said which pocket, or that the card is kept somewhere else, and never for a binder
  that's only in the app, where nothing is put.
- **Yes** files the copy as the pocket sheet does (a stack splits), without a "moved" line in its
  history. Both answers can be undone: yes to both raises one toast with one Undo that takes back
  both, since they were given together (`UndoableRemoval.goesWith`).

## Card languages (2026-12-26, 1.0.8)

A copy can be printed in German, Italian, French, Spanish or Portuguese. The catalog stays English
and keyed by TCGdex id: a German Glurak is the same catalog card as an English Charizard, so the
language is a fact about the COPY, like its condition.

- **Stored:** optional top-level `language` on `CollectionEntry` and `ScanDraft` (`CardLanguage`
  rawValue). Missing means English, and English is never written. `isSameCopy` compares it. Sync
  carries it through older builds (`SyncCodec.carryingUnknownFields`).
- **Scanner:** `ios/TheTin/Resources/card-names.json` (built by `ios/scripts/build_card_names.py`
  from TCGdex's MIT card database, pinned commit) lets the candidate pool and the name check accept
  the translated name; KP, PS and PV read as HP. The language is read from the matched name,
  printed words and the SV-era language mark (`CardLanguageReading`); unsure means English, and the
  review screen says so. Every language's words are one row in `CardLanguage.table`.
- **Price:** the catalog's dollar prices are the English card's, so a non-English copy has no
  dollar value (`GroupStats.entryValue` is nil) and drops out of every dollar total, history,
  export and report. It shows Cardmarket's `raw_eur`, marked "Cardmarket, all languages", and
  totals say how many cards they leave out.
- **Everywhere else:** the edit form and scan review show and change it; CSV export/import has a
  `language` column; Collectr and TCGplayer imports keep these five languages (others still skip);
  labels print it and carry it as QR parameter `l`; printed reports and trade sheets show it with
  the euro price; eBay searches from a non-English copy name the language.

## Tags (1.0.9)

From an App Store review: "I'd love to be able to mark which cards were a part of my OG collection
without having to stick them in their own separate tin."

- **Stored:** optional top-level `tags` on `CollectionEntry`, a plain JSON array (`CardTags`). Missing
  means none, and none is never written. There is no list of tags anywhere: a tag exists because a
  copy carries it, so backup, sync and CSV need nothing of their own. Tags that differ only in case
  are the same tag. Anything unreadable there reads as no tags and never costs the card.
- **Stacks:** `isSameCopy` compares tags, so an old copy and one pulled last week stay two rows. Tags
  are not acquisition detail: copies with the same tags still stack.
- **Older builds:** 1.0.8 can't show a tag but sends it back untouched through sync
  (`SyncCodec.carryingUnknownFields`), which works only for top-level fields. That is why a smart
  divider's tag is `CardGroup.ruleTag` and not part of `DividerRule`. Installing 1.0.8 over a newer
  build still drops tags at its first save, like every field added since.
- **Where:** edit screen; Select → Edit details (add or remove on many); View options → Filter → Tag;
  a smart divider's rule; the tin's search; the CSV's `tags` column (separated by "; ").
- **Private:** never on a published record, a shared list or tin, or a printed label.

## Decisions

1. A divider can name a default place, opt-in per divider — **built**.
2. Non-PSA slabs valued at raw NM until the catalog has that grader; the edit screen says so — **built**.
3. Copy IDs: only what the owner publishes, per card (§4) — **built**. 3b: label only, no typed
   lookup — **decided by Tomas, "Label is enough"**. Selling a card leaves its record up until the
   owner unpublishes it — **decided by Tomas, "Leave it up"** (the page never says it was sold).
   Open: 3c the published field list.
4. Opening log spreads the box price over the pulls, editable per card — **built**.
5. Grading tips: vintage and centering kept as rules of thumb; "hard to get 7+" replaced by the
   card's own PSA population — **built**. ⚠️ The PSA centering and TAG scale wording is from the
   earlier research; re-check against PSA's and TAG's pages before release.
6. Build order as listed — done.

Items 1, 2, 4 and 5 were relayed as "Go with all four"; the message they answered wasn't visible
here, so they were built as the recommended defaults and are each a small change to reverse.
