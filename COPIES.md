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
copy the app thinks is there, or empty. Display case and storage render as lists.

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

`GradingCompany`: PSA, BGS (Beckett), CGC, SGC, TAG, Other. TAG's scale is a 1–10 grade plus a
1000-point score, so a TAG slab stores `grade` (the 1–10) and `gradeLabel` ("Pristine 10 · 994").

**Prices for non-PSA slabs — [Tomas 2].** The catalog's graded prices are PSA (`graded_history`).
Options: (a) value a BGS/CGC/TAG 9 at the PSA 9 price, labelled "PSA-equivalent"; (b) value it at
raw NM until the catalog carries that grader; (c) no value, excluded from totals. **Recommend (b)**:
never shows a number we don't have, and a slab is never worth *less* than raw in our totals.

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

Whether *other* people can look an ID up is **[Tomas 3]**:

- **(a) Phone-only** (built). No server, no cost. A buyer can't verify the ID.
- **(b) Self-verifying label, still no database.** The QR carries the claim (card, condition,
  pulled-from, date) **signed** with a per-install key; the site verifies the signature in the
  browser from the QR alone. Nothing is stored anywhere, so it scales to any number of cards at $0.
  It proves "the owner of this signing key said this", not who that is.
- **(c) Public registry.** A Worker stores one ~300-byte record per ID that someone *publishes*.
  At 1,000,000 published IDs that's ~0.3 GB of R2 (cents a month — verify current pricing) and reads
  are cacheable at the edge forever, because a record only changes when the owner republishes. The
  real cost isn't storage; it's moderation and the fact that a public, scannable record of a
  valuable card is a privacy surface.

**Recommend (a) now, (b) if buyers ask to verify** — it answers "a lot of cards would cost a lot of
money" with "none, at any scale". (c) only if there's demand for transfer of ownership.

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
- **CSV:** export gains Place, Grader, Cert, Note, Copy ID columns at the end; import reads them if
  present.

## Decisions for Tomas

1. Should a divider be able to name a default place? *Recommend yes, opt-in per divider.*
2. Non-PSA slab values: *recommend raw NM until the catalog has that grader's prices.*
3. Copy IDs lookup: *recommend phone-only now; self-verifying signed labels (no database) later.*
4. Opening log cost: *recommend spreading the box price over the pulls, editable.*
5. Grading-tip wording: the "hard to get a 7+" line conflicts with the population figures — reword
   or drop? *Recommend dropping it in favour of each card's own population data.*
6. Build order: *as listed in §2–5; places and the binder check first.*
