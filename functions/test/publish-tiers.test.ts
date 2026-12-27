import { describe, it, expect, beforeEach, afterEach } from "vitest";
import Database from "better-sqlite3";
import { mkdtempSync, rmSync, readFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { splitTiers, publishTiers } from "../scripts/publish-tiers";
import { StoragePort } from "../src/pipeline/publish";
import { gzipSync } from "node:zlib";
import { createHash } from "node:crypto";

function tableExists(db: Database.Database, name: string): boolean {
  return !!db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?").get(name);
}
function rowCount(db: Database.Database, name: string): number {
  return (db.prepare(`SELECT COUNT(*) AS n FROM "${name}"`).get() as { n: number }).n;
}

describe("splitTiers", () => {
  let dir: string;
  let sourcePath: string;

  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), "publish-tiers-"));
    sourcePath = join(dir, "source.sqlite");
    const db = new Database(sourcePath);
    db.exec(`
      CREATE TABLE card(id TEXT PRIMARY KEY, name TEXT);
      CREATE TABLE price_latest(card_id TEXT, raw_usd REAL);
      CREATE TABLE price_history(card_id TEXT, date TEXT, raw_usd REAL);
      CREATE TABLE price_history_cond(card_id TEXT, condition TEXT, date TEXT, usd REAL);
      CREATE TABLE graded_history(card_id TEXT, grade TEXT, date TEXT, usd REAL);
      CREATE TABLE price_matrix(card_id TEXT, printing TEXT, condition TEXT, usd REAL, as_of TEXT);
      CREATE TABLE graded_by_printing(card_id TEXT, printing TEXT, grade TEXT, usd REAL, as_of TEXT);
      CREATE TABLE graded_price(card_id TEXT, grade TEXT, label TEXT, usd REAL, sales_count INTEGER, last_sale TEXT,
        PRIMARY KEY(card_id, grade, label)) WITHOUT ROWID;
      INSERT INTO graded_price VALUES ('c1', 'tag10', '', 80.0, 3, '2026-06-30');
      INSERT INTO card VALUES ('c1', 'Pikachu');
      INSERT INTO price_latest VALUES ('c1', 2.0);
      INSERT INTO price_history VALUES ('c1', '2026-07-01', 1.5);
      INSERT INTO price_history_cond VALUES ('c1', 'NM', '2026-07-01', 1.4);
      INSERT INTO graded_history VALUES ('c1', 'PSA10', '2026-07-01', 90.0);
      INSERT INTO price_matrix VALUES ('c1', 'Holofoil', 'Near Mint', 100.0, '2026-07-01');
      INSERT INTO graded_by_printing VALUES ('c1', 'Holofoil', '10', 90.0, '2026-07-01');
    `);
    db.close();
  });

  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  it("every tier carries other graders' latest prices, so no download is left with PSA only", () => {
    for (const path of Object.values(splitTiers(sourcePath, join(dir, "out")))) {
      const db = new Database(path);
      expect(db.prepare("SELECT grade, usd FROM graded_price").all()).toEqual([{ grade: "tag10", usd: 80 }]);
      db.close();
    }
  });

  it("casual: keeps card+latest, price_history present but EMPTY, drops cond+graded", () => {
    const { casualPath } = splitTiers(sourcePath, join(dir, "out"));
    const db = new Database(casualPath);
    expect(rowCount(db, "card")).toBe(1);
    expect(rowCount(db, "price_latest")).toBe(1);
    expect(tableExists(db, "price_history")).toBe(true);
    expect(rowCount(db, "price_history")).toBe(0);           // emptied, not dropped
    expect(tableExists(db, "price_history_cond")).toBe(false);
    expect(tableExists(db, "graded_history")).toBe(false);
    db.close();
  });

  it("average: keeps populated price_history, drops cond+graded", () => {
    const { averagePath } = splitTiers(sourcePath, join(dir, "out"));
    const db = new Database(averagePath);
    expect(rowCount(db, "price_history")).toBe(1);
    expect(tableExists(db, "price_history_cond")).toBe(false);
    expect(tableExists(db, "graded_history")).toBe(false);
    db.close();
  });

  it("expert: keeps everything", () => {
    const { expertPath } = splitTiers(sourcePath, join(dir, "out"));
    const db = new Database(expertPath);
    expect(rowCount(db, "price_history")).toBe(1);
    expect(rowCount(db, "price_history_cond")).toBe(1);
    expect(rowCount(db, "graded_history")).toBe(1);
    db.close();
  });

  it("tolerates a source without price_delta (casual simply lacks it too)", () => {
    const { casualPath } = splitTiers(sourcePath, join(dir, "out"));
    const db = new Database(casualPath);
    expect(tableExists(db, "price_delta")).toBe(false);
    db.close();
  });

  it("price_matrix + graded_by_printing land in all three tiers (latest prices, not history)", () => {
    const { casualPath, averagePath, expertPath } = splitTiers(sourcePath, join(dir, "out"));
    for (const tierPath of [casualPath, averagePath, expertPath]) {
      const t = new Database(tierPath, { readonly: true });
      for (const table of ["price_matrix", "graded_by_printing"]) {
        expect(t.prepare("SELECT name FROM sqlite_master WHERE type='table' AND name=?").get(table))
          .toBeTruthy();
      }
      t.close();
    }
  });
});

/** Builds a minimal source sqlite in its own temp dir and returns its path. Mirrors the schema
 *  used by the `publishTiers` describe block's beforeEach above. */
function seedDb(): string {
  const dir = mkdtempSync(join(tmpdir(), "publish-tiers-seed-"));
  const sourcePath = join(dir, "source.sqlite");
  const db = new Database(sourcePath);
  db.exec(`
    CREATE TABLE card(id TEXT PRIMARY KEY, name TEXT);
    CREATE TABLE price_history(card_id TEXT, date TEXT, raw_usd REAL);
    CREATE TABLE price_history_cond(card_id TEXT, condition TEXT, date TEXT, usd REAL);
    CREATE TABLE graded_history(card_id TEXT, grade TEXT, date TEXT, usd REAL);
    INSERT INTO card VALUES ('c1','Pikachu');
    INSERT INTO price_history VALUES ('c1','2026-07-01',1.5);
  `);
  db.close();
  return sourcePath;
}

class MemStore implements StoragePort {
  files = new Map<string, Buffer>();
  async save(path: string, data: Buffer) { this.files.set(path, Buffer.from(data)); }
}
const sha = (b: Buffer) => createHash("sha256").update(b).digest("hex");

describe("publishTiers", () => {
  let dir: string, sourcePath: string;
  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), "publish-tiers-pub-"));
    sourcePath = join(dir, "source.sqlite");
    const db = new Database(sourcePath);
    db.exec(`
      CREATE TABLE card(id TEXT PRIMARY KEY, name TEXT);
      CREATE TABLE price_history(card_id TEXT, date TEXT, raw_usd REAL);
      CREATE TABLE price_history_cond(card_id TEXT, condition TEXT, date TEXT, usd REAL);
      CREATE TABLE graded_history(card_id TEXT, grade TEXT, date TEXT, usd REAL);
      INSERT INTO card VALUES ('c1','Pikachu');
      INSERT INTO price_history VALUES ('c1','2026-07-01',1.5);
    `);
    db.close();
  });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  it("writes three NAS artifacts + a manifest listing all three tiers", async () => {
    const fb = new MemStore();
    const nasDir = join(dir, "nas");
    const m = await publishTiers({ sourceDbPath: sourcePath, version: 8, nasDir,
      firebaseStorage: fb, now: new Date("2026-07-12T00:00:00Z"), publishToFirebase: true });

    expect(m.version).toBe(8);
    for (const tier of ["casual", "average", "expert"] as const) {
      const entry = m.tiers[tier];
      expect(entry.path).toBe(`${tier}-v8.sqlite.gz`);
      const bytes = readFileSync(join(nasDir, "catalog", entry.path));
      expect(sha(bytes)).toBe(entry.sha256);
      expect(bytes.length).toBe(entry.sizeBytes);
    }
    expect(existsSync(join(nasDir, "catalog", "manifest.json"))).toBe(true);
    expect(existsSync(join(nasDir, "_work"))).toBe(false);
  });

  it("casual bytes on NAS are sha256-identical to the Firebase upload", async () => {
    const fb = new MemStore();
    const nasDir = join(dir, "nas");
    const m = await publishTiers({ sourceDbPath: sourcePath, version: 8, nasDir,
      firebaseStorage: fb, now: new Date("2026-07-12T00:00:00Z"), publishToFirebase: true });

    const nasCasual = readFileSync(join(nasDir, "catalog", "casual-v8.sqlite.gz"));
    const fbCasual = fb.files.get("catalog/catalog-v8.sqlite.gz")!;
    expect(sha(fbCasual)).toBe(sha(nasCasual));
    expect(sha(nasCasual)).toBe(m.tiers.casual.sha256);
  });

  it("skips Firebase when publishToFirebase is false", async () => {
    const fb = new MemStore();
    await publishTiers({ sourceDbPath: sourcePath, version: 8, nasDir: join(dir, "nas"),
      firebaseStorage: fb, now: new Date("2026-07-12T00:00:00Z"), publishToFirebase: false });
    expect(fb.files.size).toBe(0);
  });
});

describe("publishTiers → R2", () => {
  /** Records every save in call order — order is the assertion that matters most here. */
  function recorder() {
    const calls: { path: string; bytes: number; contentType: string }[] = [];
    return {
      calls,
      port: { save: async (path: string, data: Buffer, contentType: string) => {
        calls.push({ path, bytes: data.length, contentType });
      } } as StoragePort,
    };
  }

  it("uploads all three tiers and the tiered manifest under catalog/", async () => {
    const r = recorder();
    const dir = mkdtempSync(join(tmpdir(), "pub-"));
    await publishTiers({
      sourceDbPath: seedDb(), version: 42, nasDir: dir,
      firebaseStorage: r.port, now: new Date(), publishToFirebase: false, r2: r.port,
    });
    const paths = r.calls.map((c) => c.path);
    expect(paths).toContain("catalog/casual-v42.sqlite.gz");
    expect(paths).toContain("catalog/average-v42.sqlite.gz");
    expect(paths).toContain("catalog/expert-v42.sqlite.gz");
    expect(paths).toContain("catalog/manifest.json");
  });

  it("uploads the manifest LAST — a manifest naming absent objects strands every client", async () => {
    const r = recorder();
    const dir = mkdtempSync(join(tmpdir(), "pub-"));
    await publishTiers({
      sourceDbPath: seedDb(), version: 42, nasDir: dir,
      firebaseStorage: r.port, now: new Date(), publishToFirebase: false, r2: r.port,
    });
    expect(r.calls[r.calls.length - 1].path).toBe("catalog/manifest.json");
  });

  it("uploads the SAME bytes that were written to the NAS", async () => {
    const r = recorder();
    const dir = mkdtempSync(join(tmpdir(), "pub-"));
    const m = await publishTiers({
      sourceDbPath: seedDb(), version: 42, nasDir: dir,
      firebaseStorage: r.port, now: new Date(), publishToFirebase: false, r2: r.port,
    });
    const uploaded = r.calls.find((c) => c.path === "catalog/expert-v42.sqlite.gz")!;
    expect(uploaded.bytes).toBe(m.tiers.expert.sizeBytes);
  });

  it("does not touch R2 when no port is supplied", async () => {
    const r = recorder();
    const dir = mkdtempSync(join(tmpdir(), "pub-"));
    await publishTiers({
      sourceDbPath: seedDb(), version: 42, nasDir: dir,
      firebaseStorage: r.port, now: new Date(), publishToFirebase: false,
    });
    expect(r.calls).toEqual([]);
  });
});
