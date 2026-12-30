/**
 * Rebuild the two delta files the app's CatalogDeltaTests applies to its catalog fixture, using the
 * real builder, so the Swift applier is tested against what the server actually sends.
 *   npx tsx scripts/build-delta-fixture.ts
 */
import Database from "better-sqlite3";
import { copyFileSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildDelta, stampVersion, verifyDelta } from "../src/pipeline/catalog-delta";

const fixtures = join(__dirname, "../../ios/TheTin/Tests/Fixtures");
/** What each "night" does to the fixture. Between them: every price re-dated, a price moved, one
 *  NULLed, history grown, a card added with its text, a card's text changed, rows removed. */
const NIGHTS = [
  `UPDATE price_latest SET as_of = '2026-07-05';
   UPDATE price_latest SET raw_usd = 99.5 WHERE card_id = 'swsh7-215';
   INSERT INTO price_history VALUES ('swsh7-215', '2026-07-05', 99.5);
   INSERT INTO card(id, set_id, number, name, hp, types) VALUES ('sv1-99', 'sv1', '99', 'Newcomer', 70, 'Water');
   INSERT INTO card_text(card_id, name, body) VALUES ('sv1-99', 'Newcomer', 'Splashdown');`,
  `UPDATE price_latest SET as_of = '2026-07-06';
   UPDATE price_latest SET raw_usd = 101.25, raw_eur = NULL WHERE card_id = 'swsh7-215';
   DELETE FROM card_text WHERE card_id = 'sv1-25';
   INSERT INTO card_text(card_id, name, body) VALUES ('sv1-25', 'Pikachu', 'Thunderous errata');
   DELETE FROM price_latest WHERE card_id = 'sv1-1';`,
];

const dir = mkdtempSync(join(tmpdir(), "delta-fixture-"));
try {
  const at = (v: number) => join(dir, `v${v}.sqlite`);
  copyFileSync(join(fixtures, "catalog-fixture.sqlite"), at(1));
  stampVersion(at(1), 1);
  NIGHTS.forEach((sql, i) => {
    const from = i + 1, to = i + 2;
    copyFileSync(at(from), at(to));
    const db = new Database(at(to));
    db.exec(sql);
    db.close();
    stampVersion(at(to), to);
    const out = join(fixtures, `catalog-delta-${from}-${to}.sqlite`);
    buildDelta({ oldPath: at(from), newPath: at(to), outPath: out, tier: "average", from, to });
    verifyDelta(at(from), at(to), out, join(dir, "verify.sqlite"));
    console.log(`wrote ${out}`);
  });
} finally { rmSync(dir, { recursive: true, force: true }); }
