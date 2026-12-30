/**
 * How big would the nightly deltas be? Read-only: compares published expert catalogs and prints
 * sizes and counts. Nothing is published, and the inputs are never written.
 *
 *   npx tsx scripts/measure-deltas.ts <catalogDir> [workDir]
 *
 * Every tier's rows are a subset of expert's, so one comparison gives all three sizes. Needs about
 * 4 GB of scratch in workDir. The "what if" lines watch two assumptions the design rests on that only real data
 * can check: whether the weekly history dates slide every night (then almost every history row is "new"),
 * and what rounding price_delta to 0.01% would save.
 */
import Database from "better-sqlite3";
import { copyFileSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { gzipSync } from "node:zlib";
import { buildDelta, gunzipTo, NoDelta, verifyDelta, stampVersion, type TableChange } from "../src/pipeline/catalog-delta";

const EXPERT_ONLY = ["price_history_cond", "graded_history"]; // publish-tiers' BACKEND_ONLY_TABLES
const NOT_CASUAL = [...EXPERT_ONLY, "price_history", "price_delta"];
const mb = (n: number) => `${(n / 1e6).toFixed(2)} MB`;
const pct = (a: number, b: number) => (b ? `${((100 * a) / b).toFixed(1)}%` : "-");

/** The gzipped size of the delta once `drop`'s tables are left out of it. */
function sizeWithout(deltaPath: string, drop: string[], scratch: string): number {
  copyFileSync(deltaPath, scratch);
  const db = new Database(scratch);
  for (const t of drop) db.exec(`DROP TABLE IF EXISTS "up_${t}"; DROP TABLE IF EXISTS "del_${t}"; DELETE FROM delta_table WHERE name = '${t}'`);
  db.exec("VACUUM");
  db.close();
  const n = gzipSync(readFileSync(scratch), { level: 9 }).length;
  rmSync(scratch, { force: true });
  return n;
}

/** The gzipped size of one query's rows on their own. */
function sizeOf(db: Database.Database, sql: string, scratch: string): { rows: number; bytes: number } {
  rmSync(scratch, { force: true });
  db.prepare("ATTACH DATABASE ? AS s").run(scratch);
  db.exec(`CREATE TABLE s.t AS ${sql}`);
  const rows = db.prepare("SELECT COUNT(*) FROM s.t").pluck().get() as number;
  db.exec("DETACH DATABASE s");
  const bytes = gzipSync(readFileSync(scratch), { level: 9 }).length;
  rmSync(scratch, { force: true });
  return { rows, bytes };
}

async function compare(oldPath: string, newPath: string, work: string, full: Record<string, number>, verify: boolean) {
  const out = join(work, "delta.sqlite");
  const t0 = Date.now();
  let tables: TableChange[];
  try { tables = buildDelta({ oldPath, newPath, outPath: out, tier: "expert", from: 1, to: 2 }); }
  catch (e) {
    if (!(e instanceof NoDelta)) throw e;
    console.log(`  no delta possible: ${e.message}`);
    return;
  }
  const seconds = ((Date.now() - t0) / 1000).toFixed(0);
  for (const [name, tier, drop] of [["Small", "casual", NOT_CASUAL], ["Standard", "average", EXPERT_ONLY], ["Complete", "expert", []]] as const) {
    const n = sizeWithout(out, [...drop], join(work, "size.sqlite"));
    console.log(`  ${name.padEnd(9)} ${mb(n).padStart(10)}  instead of ${mb(full[tier] ?? 0).padStart(10)}  (${pct(n, full[tier] ?? 0)})`);
  }
  console.log(`  built in ${seconds}s. Rows sent, by table:`);
  for (const t of tables.filter((t) => t.upserts + t.deletes > 0).sort((a, b) => b.upserts + b.deletes - a.upserts - a.deletes)) {
    const { bytes } = { bytes: sizeWithout(out, tables.filter((x) => x.name !== t.name).map((x) => x.name), join(work, "size.sqlite")) };
    console.log(`    ${t.name.padEnd(20)} ${String(t.upserts).padStart(8)} changed or new, ${String(t.deletes).padStart(7)} gone, of ${String(t.rows).padStart(8)}  (${pct(t.upserts, t.rows)})  ${mb(bytes)}`);
  }
  if (verify) {
    const t1 = Date.now();
    const base = join(work, "stamped.sqlite");
    copyFileSync(oldPath, base);
    stampVersion(base, 1);
    verifyDelta(base, newPath, out, join(work, "verify.sqlite"));
    rmSync(base, { force: true });
    console.log(`  applied to a copy of the old catalog: every row matches the new one (${((Date.now() - t1) / 1000).toFixed(0)}s)`);
  }
  rmSync(out, { force: true });
}

function whatIf(oldPath: string, newPath: string, work: string) {
  const db = new Database(":memory:");
  db.prepare("ATTACH DATABASE ? AS o").run(oldPath);
  db.prepare("ATTACH DATABASE ? AS n").run(newPath);
  const one = (sql: string) => db.prepare(sql).pluck().get() as number;
  const scratch = join(work, "whatif.sqlite");

  console.log("\nprice_latest, cards whose value changed, by column:");
  const cols = (db.prepare("SELECT name FROM n.pragma_table_info('price_latest')").pluck().all() as string[]).filter((c) => !["card_id", "as_of"].includes(c));
  const counts = db.prepare(`SELECT ${cols.map((c) => `SUM(a."${c}" IS NOT b."${c}") AS "${c}"`).join(", ")}
    FROM o.price_latest a JOIN n.price_latest b USING(card_id)`).get() as Record<string, number>;
  console.log("  " + cols.map((c) => `${c} ${counts[c] ?? 0}`).join(", "));

  console.log("\nWeekly history: do last night's dates still exist tonight?");
  for (const [table, key] of [["price_history", ["card_id"]], ["price_history_cond", ["card_id", "condition"]], ["graded_history", ["card_id", "grade"]]] as const) {
    const on = [...key, "date"].map((k) => `b.${k} = a.${k}`).join(" AND ");
    const total = one(`SELECT COUNT(*) FROM o.${table}`);
    const kept = one(`SELECT COUNT(*) FROM o.${table} a WHERE EXISTS (SELECT 1 FROM n.${table} b WHERE ${on})`);
    console.log(`  ${table.padEnd(20)} ${kept} of ${total} (${pct(kept, total)})`);
    if (table === "graded_history") continue;
    // What if a published date stayed put, and a new point were added only once it is 6 days newer?
    const add = sizeOf(db, `SELECT a.* FROM n.${table} a LEFT JOIN (SELECT ${key.join(", ")}, MAX(date) AS last FROM o.${table} GROUP BY ${key.join(", ")}) l
      ON ${key.map((k) => `l.${k} = a.${k}`).join(" AND ")} WHERE l.last IS NULL OR julianday(a.date) - julianday(l.last) >= 6`, scratch);
    console.log(`    if published dates stayed put: ${add.rows} rows, ${mb(add.bytes)}`);
  }

  const pd = (r: (c: string) => string) => `SELECT card_id, kind, key, ${["pct_1d", "pct_7d", "pct_30d"].map((c) => `${r(c)} AS ${c}`).join(", ")}`;
  const changed = (r: (c: string) => string) => sizeOf(db, `${pd(r)} FROM n.price_delta b WHERE NOT EXISTS (SELECT 1 FROM o.price_delta a
    WHERE a.card_id = b.card_id AND a.kind = b.kind AND a.key = b.key AND ${["pct_1d", "pct_7d", "pct_30d"].map((c) => `${r(`a.${c}`)} IS ${r(`b.${c}`)}`).join(" AND ")})`, scratch);
  const [exact, rounded] = [changed((c) => c), changed((c) => `ROUND(${c}, 4)`)];
  console.log(`\nprice_delta: ${exact.rows} rows, ${mb(exact.bytes)} as published; ${rounded.rows} rows, ${mb(rounded.bytes)} if rounded to 0.01%`);
  db.close();
}

async function main() {
  const [catalogDir, workArg] = process.argv.slice(2);
  if (!catalogDir) { console.error("usage: measure-deltas.ts <catalogDir> [workDir]"); process.exit(1); }
  const work = mkdtempSync(join(workArg ?? tmpdir(), "measure-deltas-"));
  try {
    const versions = readdirSync(catalogDir).map((f) => /^expert-v(\d+)\.sqlite\.gz$/.exec(f)?.[1]).filter(Boolean).map(Number).sort((a, b) => b - a);
    const size = (tier: string, v: number) => { try { return statSync(join(catalogDir, `${tier}-v${v}.sqlite.gz`)).size; } catch { return 0; } };
    if (versions.length < 2) throw new Error("needs two published expert catalogs");
    const [now, before] = versions, week = versions.find((v) => v <= now - 7);
    const full = Object.fromEntries(["casual", "average", "expert"].map((t) => [t, size(t, now)]));
    const at = (v: number) => join(work, `v${v}.sqlite`);
    await gunzipTo(join(catalogDir, `expert-v${now}.sqlite.gz`), at(now));
    await gunzipTo(join(catalogDir, `expert-v${before}.sqlite.gz`), at(before));

    console.log(`One night, v${before} to v${now}:`);
    await compare(at(before), at(now), work, full, true);
    whatIf(at(before), at(now), work);
    rmSync(at(before), { force: true });
    if (week) {
      await gunzipTo(join(catalogDir, `expert-v${week}.sqlite.gz`), at(week));
      console.log(`\nA week in one step, v${week} to v${now}:`);
      await compare(at(week), at(now), work, full, false);
    }
    const kept = versions.reduce((n, v) => n + size("expert", v), 0);
    console.log(`\n${versions.length} expert catalogs on disk, ${(kept / 1e9).toFixed(1)} GB.`);
  } finally { rmSync(work, { recursive: true, force: true }); }
}

if (require.main === module) main().catch((e) => { console.error("measure failed:", (e as Error).message); process.exit(1); });
