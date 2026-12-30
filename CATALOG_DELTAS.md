# Catalog deltas

Since 1.0.9 the app updates its catalog by downloading what changed since the copy it has, not the
whole file. The full file is still published every night and is still the way in for a new install,
a size change, a phone that has been away too long, an older app, and anything that goes wrong.

| Part | Where |
|---|---|
| Build, prove, apply (server) | `functions/src/pipeline/catalog-delta.ts` |
| Publish, chain, prune | `functions/scripts/publish-tiers.ts` |
| Choose and apply (app) | `ios/TheTin/Sources/Catalog/CatalogDelta.swift`, `CatalogUpdater.swift` |
| Measure on real catalogs | `functions/scripts/measure-deltas.ts` |

## What a delta is

One gzipped SQLite file per night and per size, `average-d171-172.sqlite.gz`, next to the catalogs. For each table it
holds whole rows to insert or update (`up_<table>`), keys of rows that went away (`del_<table>`), the
row count before, and the row count and a checksum after.

Every price row carries `as_of`, which moves every night. Sent as it is, every row would be a change.
So a delta says once per table "rows dated the 29th are now dated the 30th", and sends only rows that
differ after that.

**Why rows and not a binary patch.** The nightly rebuilds the database from nothing, and the date
sits inside nearly every price row, so the bytes move far more than the content does. On a synthetic
pair of nights about the size of the real ones, a zstd patch was 83–86% of the full download. A finer patcher such as
bsdiff would do better (not tried), but needs both whole files in memory, over 2 GB for Complete, and
a patching library in the app. Row changes need only SQLite, which both sides already have.

## How a phone knows what it has

The server stamps the catalog version inside each file (`PRAGMA user_version`), and applying a delta
moves the stamp in the same transaction. `catalog-state.json` picks the chain; the stamp has to agree
before anything is applied.

The manifest lists each size's last 14 nights:

    "average": { "path": "average-v172.sqlite.gz", "sha256": …, "sizeBytes": …,
                 "deltas": [ { "from": 171, "to": 172, "path": …, "sha256": …, "sizeBytes": … } ] }

Apps before 1.0.9 ignore `deltas` and read `path` as they always have. The catalog server and the R2
Worker need no change: a delta is one more file under `/catalog/`.

## Applying one

1. Follow the links from the installed version to tonight's. A gap, more than 14 nights, or links
   adding up to more than half the full download: take the full file.
2. Download each link and check its sha256.
3. Clone the installed catalog and its log. The live one is only ever read.
4. For each link: check the version stamp and every table's row count, apply, check the counts. After
   the last link, check every table's checksum.
5. Open the result, swap it in, reopen. This is the same install step a full download uses, so price
   alerts and open screens behave as before.

Killed at any point, the phone still has yesterday's catalog. If the source stops answering, the app
moves to the backup, which has the same deltas. Anything else wrong (404, bad checksum, wrong base)
is written to Catalog activity and the full file is downloaded instead.

## What the server guarantees

Before a delta is published it is applied to a copy of last night's catalog and compared with
tonight's, every row of every table. If one value differs, or a table changed shape, or the delta is
over half the full size, that size gets no delta that night and its chain starts again. A delta
problem never blocks a publish. The first night after this ships has no deltas, because the previous
night's file has no stamp.

A change to the table layout therefore costs every phone one full download. Batch them.

## Sizes

Measured on the published catalogs, v174 to v175 (December 30, 2026), with `measure-deltas.ts`. One night, so
expect these to vary. Every row of the result matched the new catalog.

| Size | Full download | One night | Nights behind before the full file is used |
|---|---|---|---|
| Small | 40.84 MB | 1.56 MB (3.8%) | about 13 |
| Standard | 67.13 MB | 4.59 MB (6.8%) | about 7 |
| Complete | 215.17 MB | 6.48 MB (3.0%) | 14, the length of the list |

The last column is the half-the-full-size rule at that night's size. A phone three nights behind on
Standard downloads three links, about 14 MB, and applies them in one go. Past the limit, or across a
night when a table changed, it takes the full file once and is back on deltas the next night.

Two changes were considered and left out, because the measured gain is small:

- **Keeping published history dates in place.** The provider returns two years of points thinned to
  104. If the dates it picks slid every night, nearly every history row would be new. They don't:
  96.3% of `price_history` dates and 97.8% of `price_history_cond` dates were still there the next
  night. Pinning them would save about 0.5 MB on Standard and 2 MB on Complete, but it would mean
  overriding the provider's history with our own copy. If a night's log ever shows these tables
  sending most of their rows, look here first.
- **Rounding `price_delta`** (the 1, 7 and 30 day changes) to 0.01%. It is the largest table in a
  delta, 2.5 MB, but rounding saves only 0.6 MB, and it would change published numbers.

## Cost

Storage on the NAS grows by about 0.18 GB for 14 nights of all three sizes. R2 gets about 13 MB more a
night, 4% on top of the 323 MB of full catalogs. This code doesn't delete anything from R2, deltas or
full catalogs; only a lifecycle rule on the bucket does.

The nightly job gets longer. On its own server, building Complete's delta took 60 seconds and proving
it took 168; with the two smaller sizes, allow five to seven minutes before the catalog is published.
It needs room for two more unpacked copies of the largest catalog while it runs.

On a desktop-class machine, applying one Standard night took 4 to 5 seconds, most of it the checksum.
Time it on an old iPad before release.

## Changing the format

The TypeScript and Swift appliers must do the same thing. After any change, rebuild the app's fixtures
with `npx tsx scripts/build-delta-fixture.ts` and run both suites. A phone refuses a `format` it doesn't
know and takes the full file, so a new format is safe to publish.
