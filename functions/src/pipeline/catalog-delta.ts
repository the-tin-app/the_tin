/**
 * Catalog deltas: the difference between two nights' catalogs, as a small SQLite file a phone can
 * apply to the copy it already has instead of downloading the whole thing again.
 *
 * Table-level, not a binary diff. The nightly rebuilds the database from nothing, so two files
 * holding nearly the same rows differ in page layout; and a phone that has applied one delta no
 * longer has the published file's bytes to patch a second time. Rows are the thing both sides
 * agree on. CATALOG_DELTAS.md at the repo root has the whole design.
 *
 * The file (`DELTA_FORMAT` 1), plain SQLite, gzipped for transport:
 *   delta_meta(key, value)   format, tier, from, to
 *   delta_table(pos, name, is_virtual, cols, keys, stamp_col, stamp_old, stamp_new, n_from, n_to, check_to)
 *   up_<table>               whole rows to insert or replace
 *   del_<table>              keys of rows that went away
 *
 * `stamp_*` exists because every price row carries `as_of`, which moves every night: without it
 * every row would count as changed and the delta would be the catalog. A stamp says "rows still
 * reading last night's date now read tonight's", and only rows that differ after that are sent.
 *
 * ⚠️ `applyDelta` is mirrored in Swift (ios/TheTin/Sources/Catalog/CatalogDelta.swift). The two
 * must run the same statements in the same order; CatalogDeltaTests applies a file built here.
 */
import Database from "better-sqlite3";
import { copyFileSync, createReadStream, createWriteStream, readFileSync, rmSync } from "node:fs";
import { pipeline } from "node:stream/promises";
import { createGunzip, gzipSync } from "node:zlib";

type Db = Database.Database;

export const DELTA_FORMAT = 1;

/** Why two catalogs can't be bridged by a delta. Not a failure: phones just take the full file. */
export class NoDelta extends Error {}

interface TableShape { name: string; virtual: boolean; cols: string[]; keys: string[] }
export interface TableChange { name: string; rows: number; upserts: number; deletes: number; stamped: boolean }

const q = (id: string) => `"${id.replace(/"/g, '""')}"`;
const list = (ids: string[], prefix = "") => ids.map((c) => prefix + q(c)).join(", ");

/** The catalog version stamped inside the file itself, so what a phone has can't drift from what
 *  its state file says. 0 = published before stamping, or built by hand. */
export const readVersion = (db: Db): number => db.pragma("user_version", { simple: true }) as number;
export function stampVersion(dbPath: string, version: number): void {
  const db = new Database(dbPath);
  try {
    db.pragma(`user_version = ${Math.trunc(version)}`);
    db.pragma("wal_checkpoint(TRUNCATE)");
  } finally { db.close(); }
}

const schemaOf = (db: Db, schema: string) => JSON.stringify(db.prepare(
  `SELECT type, name, tbl_name, sql FROM ${schema}.sqlite_master ORDER BY type, name`).all());

/** Every table a delta must cover. FTS5's shadow tables are skipped: they follow their parent. */
function tablesOf(db: Db): TableShape[] {
  const all = db.prepare(
    `SELECT name, type FROM pragma_table_list WHERE schema = 'main' AND type IN ('table', 'virtual')
       AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY name`).all() as { name: string; type: string }[];
  return all.map(({ name, type }) => {
    const info = db.prepare(`SELECT name, pk FROM pragma_table_info(?) ORDER BY cid`).all(name) as { name: string; pk: number }[];
    const virtual = type === "virtual";
    const cols = info.map((c) => c.name);
    // An FTS5 table has no declared key; ours carry the card they index.
    const keys = virtual ? cols.filter((c) => c === "card_id")
      : info.filter((c) => c.pk > 0).sort((a, b) => a.pk - b.pk).map((c) => c.name);
    if (keys.length === 0) throw new NoDelta(`${name} has no key to match rows on`);
    return { name, virtual, cols, keys };
  });
}

/** One integer per table that moves when its contents do. Plain SQL so the phone computes the same
 *  number with no hashing code of its own, integer arithmetic so row order can't matter. It guards
 *  against applying to the wrong base; the builder proves the delta itself with a full comparison. */
export function checksumSql(table: string, cols: string[]): string {
  const terms = cols.map((c, i) => {
    const v = q(c);
    return `${i + 1} * CASE typeof(${v}) WHEN 'real' THEN CAST(${v} * 10000 AS INTEGER) WHEN 'integer' THEN ${v} `
      + `WHEN 'text' THEN length(${v}) * 1009 + ifnull(unicode(${v}), 0) + ifnull(unicode(substr(${v}, -1)), 0) ELSE 7 END`;
  });
  return `SELECT COUNT(*) AS n, ifnull(SUM(${terms.join(" + ")}), 0) AS chk FROM ${q(table)}`;
}

/** Better to lose precision nowhere: SUM can pass 2^53, so read it as text. */
function checksum(db: Db, table: string, cols: string[]): { n: number; chk: string } {
  return db.prepare(`SELECT n, CAST(chk AS TEXT) AS chk FROM (${checksumSql(table, cols)})`).get() as { n: number; chk: string };
}

function commonest(db: Db, schema: string, table: string, col: string): string | null {
  const r = db.prepare(`SELECT ${q(col)} AS v FROM ${schema}.${q(table)} GROUP BY 1 ORDER BY COUNT(*) DESC, 1 LIMIT 1`)
    .get() as { v: string | null } | undefined;
  return r?.v ?? null;
}

/**
 * Write the delta that turns the catalog at `oldPath` into the one at `newPath`, both plain SQLite.
 * Throws `NoDelta` when the two can't be bridged. The result is not proven until `verifyDelta`.
 */
export function buildDelta(opts: {
  oldPath: string; newPath: string; outPath: string; tier: string; from: number; to: number;
}): TableChange[] {
  rmSync(opts.outPath, { force: true });
  const db = new Database(opts.outPath);
  try {
    db.pragma("synchronous = OFF"); // a lost delta is rebuilt, never recovered
    db.pragma("foreign_keys = OFF");
    db.prepare("ATTACH DATABASE ? AS o").run(opts.oldPath);
    db.prepare("ATTACH DATABASE ? AS n").run(opts.newPath);
    // A new column or table changes what every row means. Rare, and a full download handles it.
    if (schemaOf(db, "o") !== schemaOf(db, "n")) throw new NoDelta("the tables changed shape");

    const shape = new Database(opts.newPath, { readonly: true });
    let tables: TableShape[];
    try { tables = tablesOf(shape); } finally { shape.close(); }

    db.exec(`
      CREATE TABLE delta_meta(key TEXT PRIMARY KEY, value NUMERIC) WITHOUT ROWID;
      CREATE TABLE delta_table(pos INTEGER PRIMARY KEY, name TEXT NOT NULL, is_virtual INTEGER NOT NULL, cols TEXT NOT NULL, keys TEXT NOT NULL,
        stamp_col TEXT, stamp_old TEXT, stamp_new TEXT,
        n_from INTEGER NOT NULL, n_to INTEGER NOT NULL, check_to TEXT NOT NULL);`);
    const meta = db.prepare("INSERT INTO delta_meta VALUES (?, ?)");
    for (const [k, v] of Object.entries({ format: DELTA_FORMAT, tier: opts.tier, from: opts.from, to: opts.to })) meta.run(k, v);

    const changes: TableChange[] = [];
    tables.forEach((t, pos) => {
      let [o, n] = [`o.${q(t.name)}`, `n.${q(t.name)}`];
      if (t.virtual) {
        // FTS5 can't be looked up by an unindexed column, so compare keyed copies.
        for (const side of ["o", "n"]) {
          db.exec(`CREATE TEMP TABLE ${q(`${side}_${t.name}`)} AS SELECT ${list(t.cols)} FROM ${side}.${q(t.name)}`);
          try { db.exec(`CREATE UNIQUE INDEX temp.${q(`k${side}_${t.name}`)} ON ${q(`${side}_${t.name}`)}(${list(t.keys)})`); }
          catch { throw new NoDelta(`${t.name} holds two rows for one key`); }
        }
        [o, n] = [`temp.${q(`o_${t.name}`)}`, `temp.${q(`n_${t.name}`)}`];
      }
      const nFrom = db.prepare(`SELECT COUNT(*) FROM ${o}`).pluck().get() as number;

      const stampCol = t.cols.includes("as_of") && !t.keys.includes("as_of") ? "as_of" : null;
      const [stampOld, stampNew] = stampCol
        ? [commonest(db, "o", t.name, stampCol), commonest(db, "n", t.name, stampCol)] : [null, null];
      const stamped = stampCol != null && stampOld != null && stampNew != null && stampOld !== stampNew;

      const same = (a: string, b: string) => t.keys.map((k) => `${a}.${q(k)} = ${b}.${q(k)}`).join(" AND ");
      const equal = t.cols.filter((c) => !t.keys.includes(c)).map((c) => stamped && c === stampCol
        ? `(CASE WHEN x.${q(c)} IS @old THEN @new ELSE x.${q(c)} END) IS y.${q(c)}` : `x.${q(c)} IS y.${q(c)}`);
      const args = stamped ? [{ old: stampOld, new: stampNew }] : [];

      db.exec(`CREATE TABLE ${q(`up_${t.name}`)}(${list(t.cols)});
               CREATE TABLE ${q(`del_${t.name}`)}(${list(t.keys)});`);
      const upserts = db.prepare(`INSERT INTO ${q(`up_${t.name}`)} SELECT ${list(t.cols, "y.")} FROM ${n} y
        WHERE NOT EXISTS (SELECT 1 FROM ${o} x WHERE ${[same("x", "y"), ...equal].join(" AND ")})
        ORDER BY ${list(t.keys, "y.")}`).run(...args).changes;
      const deletes = db.prepare(`INSERT INTO ${q(`del_${t.name}`)} SELECT ${list(t.keys, "x.")} FROM ${o} x
        WHERE NOT EXISTS (SELECT 1 FROM ${n} y WHERE ${same("x", "y")}) ORDER BY ${list(t.keys, "x.")}`).run().changes;

      const end = new Database(opts.newPath, { readonly: true });
      let target: { n: number; chk: string };
      try { target = checksum(end, t.name, t.cols); } finally { end.close(); }
      db.prepare("INSERT INTO delta_table VALUES (?,?,?,?,?,?,?,?,?,?,?)").run(
        pos, t.name, t.virtual ? 1 : 0, JSON.stringify(t.cols), JSON.stringify(t.keys),
        stamped ? stampCol : null, stamped ? stampOld : null, stamped ? stampNew : null, nFrom, target.n, target.chk);
      changes.push({ name: t.name, rows: target.n, upserts, deletes, stamped });
    });
    db.exec("DETACH DATABASE o; DETACH DATABASE n");
    db.exec("VACUUM");
    return changes;
  } finally { db.close(); }
}

/**
 * Apply a delta IN PLACE to a disposable copy of a catalog: on a throw the caller deletes it. The
 * phone never runs this on the catalog it is reading. The Swift side also turns the journal off,
 * which better-sqlite3 doesn't allow; it changes speed, not the result.
 */
export function applyDelta(dbPath: string, deltaPath: string, opts: { check?: boolean } = {}): void {
  const db = new Database(dbPath);
  try {
    db.pragma("foreign_keys = OFF");
    db.pragma("synchronous = OFF");
    db.pragma("cache_size = -65536"); // 64 MB; the default 2 MB rereads every page several times
    db.prepare("ATTACH DATABASE ? AS d").run(deltaPath);
    const meta = new Map((db.prepare("SELECT key, value FROM d.delta_meta").all() as { key: string; value: unknown }[])
      .map((r) => [r.key, r.value]));
    if (meta.get("format") !== DELTA_FORMAT) throw new Error(`delta format ${meta.get("format")} is not ${DELTA_FORMAT}`);
    if (readVersion(db) !== meta.get("from")) throw new Error(`delta starts at v${meta.get("from")}, catalog is v${readVersion(db)}`);
    const tables = db.prepare("SELECT * FROM d.delta_table ORDER BY pos").all() as {
      name: string; is_virtual: number; cols: string; keys: string; stamp_col: string | null; stamp_old: string | null; stamp_new: string | null;
      n_from: number; n_to: number; check_to: string }[];
    db.transaction(() => {
      for (const t of tables) {
        const cols = JSON.parse(t.cols) as string[], keys = JSON.parse(t.keys) as string[];
        const [name, up, del] = [q(t.name), `d.${q(`up_${t.name}`)}`, `d.${q(`del_${t.name}`)}`];
        const count = () => db.prepare(`SELECT COUNT(*) FROM main.${name}`).pluck().get() as number;
        if (count() !== t.n_from) throw new Error(`${t.name} has ${count()} rows, delta expects ${t.n_from}`);
        if (t.stamp_col) db.prepare(`UPDATE main.${name} SET ${q(t.stamp_col)} = ? WHERE ${q(t.stamp_col)} = ?`).run(t.stamp_new, t.stamp_old);
        const inKeys = (rows: string) => `(${list(keys)}) IN (SELECT ${list(keys)} FROM ${rows})`;
        const insert = `INSERT INTO main.${name}(${list(cols)}) SELECT ${list(cols)} FROM ${up} WHERE true`;
        db.exec(`DELETE FROM main.${name} WHERE ${inKeys(del)}`);
        if (t.is_virtual) {
          db.exec(`DELETE FROM main.${name} WHERE ${inKeys(up)}`); // FTS5 has no upsert
          db.exec(insert);
        } else {
          // Updated where they sit. Delete-and-insert moves every changed row to the end of the
          // table, and a phone that only ever takes deltas would grow a file full of holes.
          const rest = cols.filter((c) => !keys.includes(c));
          db.exec(`${insert} ON CONFLICT(${list(keys)}) DO ${rest.length
            ? `UPDATE SET ${rest.map((c) => `${q(c)} = excluded.${q(c)}`).join(", ")}` : "NOTHING"}`);
        }
        if (opts.check === false) { if (count() !== t.n_to) throw new Error(`${t.name} ended with the wrong number of rows`); }
        else {
          const end = checksum(db, t.name, cols);
          if (end.n !== t.n_to || end.chk !== t.check_to) throw new Error(`${t.name} doesn't match the published catalog`);
        }
      }
      db.pragma(`user_version = ${meta.get("to")}`);
    })();
    db.exec("DETACH DATABASE d");
    db.pragma("wal_checkpoint(TRUNCATE)");
  } finally { db.close(); }
}

/** Prove a delta before anyone can download it: apply it to a copy of the old catalog and compare
 *  every row of every table with the new one. Throws if a single value differs. */
export function verifyDelta(oldPath: string, newPath: string, deltaPath: string, scratchPath: string): void {
  copyFileSync(oldPath, scratchPath);
  try {
    applyDelta(scratchPath, deltaPath);
    const db = new Database(scratchPath);
    try {
      db.prepare("ATTACH DATABASE ? AS n").run(newPath);
      if (schemaOf(db, "main") !== schemaOf(db, "n")) throw new Error("schemas differ after applying");
      for (const t of tablesOf(db)) {
        for (const [a, b] of [["main", "n"], ["n", "main"]]) {
          const extra = db.prepare(`SELECT 1 FROM (SELECT ${list(t.cols)} FROM ${a}.${q(t.name)} EXCEPT
            SELECT ${list(t.cols)} FROM ${b}.${q(t.name)}) LIMIT 1`).get();
          if (extra) throw new Error(`${t.name} differs from the published catalog after applying`);
        }
      }
    } finally { db.close(); }
  } finally { for (const s of ["", "-wal", "-shm"]) rmSync(scratchPath + s, { force: true }); }
}

/** Streamed: an expert catalog is over a gigabyte unpacked, and gunzipSync puts all of it on the
 *  heap, which has OOM-killed a 2.5 GB host (see validate-deltas.ts). */
export async function gunzipTo(gzPath: string, outPath: string): Promise<void> {
  await pipeline(createReadStream(gzPath), createGunzip(), createWriteStream(outPath));
}

/** Build + prove + gzip. `oldPath`/`newPath` are plain SQLite; everything scratch lands beside `outPath`. */
export function makeDelta(opts: {
  oldPath: string; newPath: string; outPath: string; tier: string; from: number; to: number;
}): { gz: Buffer; tables: TableChange[] } {
  const tables = buildDelta(opts);
  try {
    verifyDelta(opts.oldPath, opts.newPath, opts.outPath, `${opts.outPath}.verify`);
    const gz = gzipSync(readFileSync(opts.outPath), { level: 9 });
    return { gz, tables };
  } finally { rmSync(opts.outPath, { force: true }); }
}
