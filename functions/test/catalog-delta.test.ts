import { describe, it, expect, beforeEach, afterEach } from "vitest";
import Database from "better-sqlite3";
import { copyFileSync, existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { gunzipSync, gzipSync } from "node:zlib";
import { createHash } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildCatalog } from "../src/pipeline/catalog";
import { applyDelta, buildDelta, makeDelta, NoDelta, readVersion, stampVersion, verifyDelta } from "../src/pipeline/catalog-delta";
import { runOvernightSweep } from "../src/pipeline/overnight-sweep-core";
import { publishTiers, pruneOldArtifacts, type NasManifest } from "../scripts/publish-tiers";
import type { StoragePort } from "../src/pipeline/publish";

const CARDS = 400;
const id = (i: number) => `s1-${i}`;

/** Two ways a real catalog comes to have `graded_price`: built with it, or, where the job runs a build
 *  from before it, added by the sweep: last, and declared without REFERENCES. Both get published. */
const LAYOUTS = ["built with slab prices", "slab prices added by the sweep"] as const;
let layout: (typeof LAYOUTS)[number] = LAYOUTS[0];

/** A catalog in the real schema, built from nothing the way the nightly does. `seed` moves nothing
 *  but the numbers it is asked to: two nights with no price change differ only in `as_of`. */
async function night(path: string, asOf: string, opts: { cards?: number; usd?: (i: number) => number } = {}) {
  const n = opts.cards ?? CARDS;
  const usd = opts.usd ?? ((i: number) => 1 + i / 7);
  buildCatalog({
    sets: [{ id: "s1", name: "Set One", releaseDate: "2026-01-01", cardCountTotal: n, printedTotal: n, serie: "SV" }],
    cardsBySet: new Map([["s1", Array.from({ length: n }, (_, i) => ({
      id: id(i), localId: String(i), name: `Card ${i}`, hp: 60, types: ["Fire"], rarity: i % 3 ? "Common" : null, artist: `Artist ${i * 7919 % 97}`,
      text: `Flip ${i} coins, then ${createHash("sha1").update(String(i)).digest("hex")}`, attacks: [], imageBase: null, rawUsd: usd(i), rawEur: i % 2 ? usd(i) * 0.9 : null,
    }))]]) as any,
    prices: new Map(), scenes: [], asOf, dexByCard: new Map(), pokemonNames: new Map(),
  }, path);
  const db = new Database(path);
  if (layout === LAYOUTS[1]) db.exec("DROP TABLE IF EXISTS graded_price");
  // No sets to sweep: this only lays out the tables, as it does every night after the build.
  await runOvernightSweep(db, { getSetEnrichment: async () => [], getPopulation: async () => [] }, [],
    { setsDone: new Set(), popBatchesDone: new Set(), markSet() {}, markPopBatch() {} }, { populationEnabled: false, asOf }, () => false);
  const cond = db.prepare("INSERT INTO price_by_condition(card_id, condition, usd, sales_count, as_of) VALUES (?,?,?,?,?)");
  const hist = db.prepare("INSERT INTO price_history VALUES (?,?,?)");
  const slab = db.prepare("INSERT INTO graded_price(card_id, grade, label, usd, sales_count, last_sale) VALUES (?,?,?,?,?,?)");
  const gh = db.prepare("INSERT INTO graded_history VALUES (?,?,?,?)");
  db.transaction(() => {
    for (let i = 0; i < n; i++) {
      cond.run(id(i), "Near Mint", usd(i), i % 5 ? i : null, asOf);
      hist.run(id(i), "2026-12-01", 1 + i / 11);
      slab.run(id(i), "tag10", "", 50 + i, 2, null);
      gh.run(id(i), "psa10", "2026-12-01", 80 + i);
    }
  })();
  db.prepare("INSERT INTO sealed_product VALUES (?,?,?,?,?,?,?)").run(501, "Booster Box", "s1", "Booster Box", usd(1), null, asOf);
  db.close();
}

const dump = (path: string) => {
  const db = new Database(path, { readonly: true });
  const names = (db.prepare("SELECT name FROM pragma_table_list WHERE schema='main' AND type IN ('table','virtual') AND name NOT LIKE 'sqlite%' ORDER BY 1").all() as { name: string }[]).map((r) => r.name);
  const out = Object.fromEntries(names.map((t) => [t, (db.prepare(`SELECT * FROM "${t}"`).all()).map((r) => JSON.stringify(r)).sort()]));
  db.close();
  return out;
};
const sql = (path: string, text: string) => { const db = new Database(path); db.exec(text); db.close(); };

describe.each(LAYOUTS)("catalog delta, %s", (l) => {
  beforeEach(() => { layout = l; });
  let dir: string, a: string, b: string, d: string;
  const delta = () => buildDelta({ oldPath: a, newPath: b, outPath: d, tier: "expert", from: 1, to: 2 });
  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), "delta-"));
    [a, b, d] = ["a", "b", "d"].map((n) => join(dir, `${n}.sqlite`));
  });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));
  const nights = async (bOpts = {}) => { await night(a, "2026-12-29"); await night(b, "2026-12-30", bOpts); stampVersion(a, 1); stampVersion(b, 2); };

  it("a night where only the date moved sends no rows, and still lands on tonight's date", async () => {
    await nights();
    const t = delta();
    expect(t.reduce((n, x) => n + x.upserts + x.deletes, 0)).toBe(0);
    expect(t.filter((x) => x.stamped).map((x) => x.name)).toEqual(["price_by_condition", "price_latest", "sealed_product"]);
    applyDelta(a, d);
    expect(dump(a)).toEqual(dump(b));
  });

  it("changed, new and removed rows, NULLs both ways, history, slabs and searchable text all arrive", async () => {
    await nights({ cards: CARDS + 5, usd: (i: number) => (i % 10 === 0 ? 99.5 + i : 1 + i / 7) });
    sql(b, `
      DELETE FROM price_by_condition WHERE card_id = 's1-3';
      UPDATE price_latest SET raw_eur = NULL WHERE card_id = 's1-1';
      UPDATE price_latest SET psa10 = 500 WHERE card_id = 's1-2';
      UPDATE price_latest SET as_of = '2026-12-11' WHERE card_id = 's1-4';
      INSERT INTO price_history VALUES ('s1-0', '2026-12-30', 12.5);
      UPDATE graded_price SET usd = 77, last_sale = '2026-12-28' WHERE card_id = 's1-9';
      DELETE FROM card_text WHERE card_id = 's1-7';
      INSERT INTO card_text(card_id, name, body) VALUES ('s1-7', 'Card 7', 'errata zorbified');`);
    const t = new Map(delta().map((x) => [x.name, x]));
    expect(t.get("price_by_condition")!.deletes).toBe(1);
    expect(t.get("card_text")!.upserts).toBe(6);
    expect(t.get("graded_history")!.upserts).toBe(5);
    expect(t.get("price_latest")!.upserts).toBeLessThan(60);
    applyDelta(a, d);
    expect(dump(a)).toEqual(dump(b));
    const db = new Database(a);
    expect(readVersion(db)).toBe(2);
    expect(db.prepare("SELECT card_id FROM card_text WHERE card_text MATCH 'zorbified'").pluck().all()).toEqual(["s1-7"]);
    expect(db.pragma("integrity_check", { simple: true })).toBe("ok");
    expect(db.pragma("journal_mode", { simple: true })).toBe("wal"); // the app's pool reads a WAL file
    db.close();
  });

  it("a changed column or table is not bridged", async () => {
    await nights();
    sql(b, "ALTER TABLE price_latest ADD COLUMN extra REAL");
    expect(delta).toThrow(NoDelta);
  });

  it("refuses a catalog that isn't the one the delta starts from", async () => {
    await nights({ usd: (i: number) => 2 + i / 7 });
    delta();
    const wrong = join(dir, "wrong.sqlite");
    const attempt = (change: string) => { copyFileSync(a, wrong); sql(wrong, change); return () => applyDelta(wrong, d); };
    expect(attempt("PRAGMA user_version = 7")).toThrow(/starts at v1/);
    expect(attempt("PRAGMA user_version = 0")).toThrow(/starts at v1/); // published before stamping
    expect(attempt("DELETE FROM price_history WHERE card_id = 's1-5'")).toThrow(/price_history has 399 rows/);
    // Same version, same row counts, one price off: only the checksum can see it.
    expect(attempt("UPDATE price_history SET raw_usd = raw_usd + 0.01 WHERE card_id = 's1-5'")).toThrow(/price_history doesn't match/);
    expect(attempt("UPDATE card SET name = 'Card 05' WHERE id = 's1-5'")).toThrow(/card doesn't match/);
    expect(attempt("SELECT 1")).not.toThrow();
  });

  it("a delta that doesn't reproduce the new catalog is caught before it can be published", async () => {
    await nights({ usd: (i: number) => 2 + i / 7 });
    delta();
    sql(d, "UPDATE up_price_latest SET raw_usd = 1 WHERE card_id = 's1-5'");
    expect(() => verifyDelta(a, b, d, join(dir, "v.sqlite"))).toThrow(/price_latest/);
    expect(existsSync(join(dir, "v.sqlite"))).toBe(false);
  });

  it("leaves both inputs untouched and no scratch behind", async () => {
    await nights({ usd: (i: number) => 2 + i / 7 });
    const sha = (p: string) => createHash("sha256").update(readFileSync(p)).digest("hex");
    const before = [sha(a), sha(b)];
    makeDelta({ oldPath: a, newPath: b, outPath: d, tier: "casual", from: 1, to: 2 });
    expect([sha(a), sha(b)]).toEqual(before);
    expect(readdirSync(dir).filter((f) => !/^[ab]\.sqlite(-wal|-shm)?$/.test(f))).toEqual([]);
  });
});

describe("the app's delta fixtures", () => {
  // CatalogDeltaTests.swift applies these same files. If the format moves, this fails first and
  // says to rebuild them: npx tsx scripts/build-delta-fixture.ts
  const fixtures = join(__dirname, "../../ios/TheTin/Tests/Fixtures");
  it("still apply, one after the other", () => {
    const dir = mkdtempSync(join(tmpdir(), "delta-fx-"));
    try {
      const phone = join(dir, "phone.sqlite");
      copyFileSync(join(fixtures, "catalog-fixture.sqlite"), phone);
      stampVersion(phone, 1);
      for (const f of ["catalog-delta-1-2.sqlite", "catalog-delta-2-3.sqlite"]) applyDelta(phone, join(fixtures, f));
      const db = new Database(phone);
      expect(readVersion(db)).toBe(3);
      expect(db.prepare("SELECT raw_usd, as_of FROM price_latest WHERE card_id = 'swsh7-215'").get()).toEqual({ raw_usd: 101.25, as_of: "2026-07-06" });
      db.close();
    } finally { rmSync(dir, { recursive: true, force: true }); }
  });
});

describe.each(LAYOUTS)("publishTiers with deltas, %s", (l) => {
  beforeEach(() => { layout = l; });
  let dir: string;
  const files = new Map<string, Buffer>(), order: string[] = [];
  const r2: StoragePort = { save: async (p, data) => { files.set(p, data); order.push(p); } };
  const cat = (f = "") => join(dir, "nas", "catalog", f);
  const publish = async (v: number, opts: Parameters<typeof night>[2] = {}, tweak = "") => {
    const src = join(dir, `src-${v}.sqlite`);
    await night(src, `2026-12-${String(v).padStart(2, "0")}`, opts);
    if (tweak) sql(src, tweak);
    return publishTiers({ sourceDbPath: src, version: v, nasDir: join(dir, "nas"), firebaseStorage: r2,
      now: new Date(Date.UTC(2026, 11, v, 8)), publishToFirebase: false, r2 });
  };
  const unpack = (f: string, as: string) => { const p = join(dir, as); writeFileSync(p, gunzipSync(readFileSync(cat(f)))); return p; };
  const move = (v: number) => ({ usd: (i: number) => 1 + i / 7 + (i % 20 === v % 20 ? v : 0) });
  beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "delta-pub-")); files.clear(); order.length = 0; });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  it("three nights: a phone still on the first one reaches exactly tonight's catalog, in every tier", async () => {
    const first = await publish(1, move(1));
    expect(first.tiers.average.deltas).toBeUndefined();
    await publish(2, move(2));
    const m = await publish(3, { ...move(3), cards: CARDS + 2 });
    for (const tier of ["casual", "average", "expert"] as const) {
      const chain = m.tiers[tier].deltas!;
      expect(chain.map((d) => [d.from, d.to, d.path])).toEqual([[1, 2, `${tier}-d1-2.sqlite.gz`], [2, 3, `${tier}-d2-3.sqlite.gz`]]);
      const phone = unpack(`${tier}-v1.sqlite.gz`, `phone-${tier}.sqlite`);
      for (const d of chain) {
        const gz = readFileSync(cat(d.path));
        expect(createHash("sha256").update(gz).digest("hex")).toBe(d.sha256);
        expect(gz.length).toBe(d.sizeBytes);
        expect(files.get(`catalog/${d.path}`)!.equals(gz)).toBe(true); // the backup serves the same bytes
        applyDelta(phone, unpack(d.path, "d.sqlite"));
      }
      expect(dump(phone)).toEqual(dump(unpack(m.tiers[tier].path, `full-${tier}.sqlite`)));
    }
    expect(order.at(-1)).toBe("catalog/manifest.json");
    expect(existsSync(join(dir, "nas", "_work"))).toBe(false);
  });

  it("the keys apps before 1.0.9 read are all still there", async () => {
    await publish(1, move(1));
    await publish(2, move(2));
    const t = (JSON.parse(readFileSync(cat("manifest.json"), "utf8")) as NasManifest).tiers.average;
    expect(t.path).toBe("average-v2.sqlite.gz");
    expect(t.sizeBytes).toBe(readFileSync(cat(t.path)).length);
  });

  it("a changed table ends the chain, and the night after starts a new one", async () => {
    await publish(1, move(1));
    await publish(2, move(2));
    const m3 = await publish(3, move(3), "CREATE TABLE brand_new(card_id TEXT PRIMARY KEY)");
    expect(m3.tiers.average.deltas).toBeUndefined();
    expect(readdirSync(cat()).filter((f) => f.includes("-d"))).toEqual([]);
    const m4 = await publish(4, move(4), "CREATE TABLE brand_new(card_id TEXT PRIMARY KEY)");
    expect(m4.tiers.average.deltas!.map((d) => [d.from, d.to])).toEqual([[3, 4]]);
  });

  it("the night the job starts building slab prices itself is one full download, then links again", async () => {
    const table = (ref: string) => `DROP TABLE graded_price;
      CREATE TABLE graded_price(card_id TEXT NOT NULL${ref}, grade TEXT NOT NULL, label TEXT NOT NULL,
        usd REAL NOT NULL, sales_count INTEGER NOT NULL, last_sale TEXT, PRIMARY KEY(card_id, grade, label)) WITHOUT ROWID;
      INSERT INTO graded_price VALUES ('s1-1', 'tag10', '', 50, 2, NULL)`;
    await publish(1, move(1), table(""));
    expect((await publish(2, move(2), table(""))).tiers.casual.deltas!.length).toBe(1);
    expect((await publish(3, move(3), table(" REFERENCES card(id)"))).tiers.casual.deltas).toBeUndefined();
    expect((await publish(4, move(4), table(" REFERENCES card(id)"))).tiers.casual.deltas!.map((d) => [d.from, d.to])).toEqual([[3, 4]]);
  });

  it("last night's file missing or damaged: the catalog publishes, without deltas", async () => {
    await publish(1, move(1));
    rmSync(cat("casual-v1.sqlite.gz"));
    writeFileSync(cat("average-v1.sqlite.gz"), "not a gzip");
    const m = await publish(2, move(2));
    expect(m.version).toBe(2);
    expect(m.tiers.casual.deltas).toBeUndefined();
    expect(m.tiers.average.deltas).toBeUndefined();
    expect(m.tiers.expert.deltas!.length).toBe(1);
  });

  it("the first night after this ships: last night's file carries no version, so no delta yet", async () => {
    await publish(1, move(1));
    for (const tier of ["casual", "average", "expert"]) {
      const old = unpack(`${tier}-v1.sqlite.gz`, "unstamped.sqlite");
      sql(old, "PRAGMA user_version = 0; PRAGMA wal_checkpoint(TRUNCATE)");
      writeFileSync(cat(`${tier}-v1.sqlite.gz`), gzipSync(readFileSync(old)));
    }
    expect((await publish(2, move(2))).tiers.average.deltas).toBeUndefined();
    expect((await publish(3, move(3))).tiers.average.deltas!.map((d) => [d.from, d.to])).toEqual([[2, 3]]);
  });

  it("a night where everything moved is left to the full download", async () => {
    await publish(1);
    const m = await publish(2, { usd: (i) => Math.sin(i) * 1000 + 2000 }, `UPDATE card SET artist = hex(randomblob(60)), detail = hex(randomblob(200))`);
    expect(m.tiers.casual.deltas).toBeUndefined();
  });

  it("keeps two weeks of links and deletes the files behind the ones it drops", async () => {
    for (let v = 1; v <= 17; v++) await publish(v, move(v));
    const chain = (JSON.parse(readFileSync(cat("manifest.json"), "utf8")) as NasManifest).tiers.casual.deltas!;
    expect(chain.length).toBe(14);
    expect([chain[0].from, chain.at(-1)!.to]).toEqual([3, 17]);
    expect(readdirSync(cat()).filter((f) => f.startsWith("casual-d")).length).toBe(14);
    expect(pruneOldArtifacts(cat(), JSON.parse(readFileSync(cat("manifest.json"), "utf8")), new Date(Date.UTC(2026, 11, 17, 9)))).toEqual([]);
  });
});
