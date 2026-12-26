import Database from "better-sqlite3";
import type { TcgdexCard, TcgdexSet } from "../upstream/tcgdex";
import type { PptPrice } from "../upstream/ppt";
import type { ArtScene } from "./connectedArt";
import { PSA_COLUMNS } from "./ppt-export";

export interface CatalogInput {
  sets: TcgdexSet[];
  cardsBySet: Map<string, TcgdexCard[]>;
  prices: Map<string, PptPrice>;
  scenes: ArtScene[];
  asOf: string;
  dexByCard: Map<string, number[]>;
  pokemonNames: Map<number, string>;
  twins?: [string, string][];
}

const SCHEMA = `
CREATE TABLE set_info(id TEXT PRIMARY KEY, name TEXT NOT NULL, release_date TEXT, total INTEGER NOT NULL, printed_total INTEGER, era TEXT, rep_card_id TEXT);
CREATE TABLE card(id TEXT PRIMARY KEY, set_id TEXT NOT NULL REFERENCES set_info(id), number TEXT NOT NULL,
  name TEXT NOT NULL, hp INTEGER, types TEXT, rarity TEXT, artist TEXT, image_base TEXT, image_url TEXT, tcgplayer_id INTEGER,
  attacks TEXT, detail TEXT);
CREATE VIRTUAL TABLE card_text USING fts5(card_id UNINDEXED, name, body);
-- raw_printing records WHICH printing raw_usd quotes. The pick falls through to the next printing
-- when the primary has no market price that night, so the column can change identity between
-- artifacts; without recording it, a day-over-day diff silently measures the spread between two
-- printings instead of a price move (that is how a card read +1800% while its own detail said +0.2%).
-- price_source is the PPT product (its tcgPlayerId) the card's PPT prices came from that night. A
-- printing LABEL can match across a re-match of the product behind it; this can't. NULL when the
-- sweep never reached the card. computePriceDeltas refuses to diff a card whose source moved.
CREATE TABLE price_latest(card_id TEXT PRIMARY KEY REFERENCES card(id), raw_usd REAL, raw_eur REAL,
  psa1 REAL, psa2 REAL, psa3 REAL, psa4 REAL, psa5 REAL, psa6 REAL,
  psa7 REAL, psa8 REAL, psa9 REAL, psa10 REAL, sellers INTEGER, listings INTEGER, low_usd REAL,
  raw_printing TEXT, price_source INTEGER, as_of TEXT NOT NULL);
CREATE TABLE connected_art(scene_id TEXT NOT NULL, kind TEXT NOT NULL DEFAULT 'combined', title TEXT NOT NULL, card_id TEXT NOT NULL, position INTEGER NOT NULL,
  PRIMARY KEY(scene_id, card_id));
CREATE TABLE pokemon(dex_id INTEGER PRIMARY KEY, name TEXT NOT NULL, rep_card_id TEXT);
CREATE TABLE card_dex(card_id TEXT NOT NULL, dex_id INTEGER NOT NULL, PRIMARY KEY(card_id, dex_id));
CREATE TABLE price_history(card_id TEXT NOT NULL REFERENCES card(id), date TEXT NOT NULL, raw_usd REAL NOT NULL,
  PRIMARY KEY(card_id, date));
CREATE INDEX idx_card_dex_dex ON card_dex(dex_id);
CREATE INDEX idx_card_set ON card(set_id);
CREATE INDEX idx_card_tcgplayer ON card(tcgplayer_id);
CREATE INDEX idx_price_history_card ON price_history(card_id);
CREATE TABLE population(card_id TEXT NOT NULL REFERENCES card(id), grader TEXT NOT NULL, grade TEXT NOT NULL,
  count INTEGER, gem_rate REAL, total_population INTEGER, as_of TEXT NOT NULL,
  PRIMARY KEY(card_id, grader, grade));
CREATE TABLE graded_history(card_id TEXT NOT NULL REFERENCES card(id), grade TEXT NOT NULL, date TEXT NOT NULL,
  usd REAL NOT NULL, PRIMARY KEY(card_id, grade, date));
CREATE INDEX idx_population_card ON population(card_id);
CREATE INDEX idx_graded_history_card ON graded_history(card_id);
CREATE TABLE graded_sales(card_id TEXT NOT NULL REFERENCES card(id), grade TEXT NOT NULL,
  sales_count INTEGER NOT NULL, confidence TEXT, as_of TEXT NOT NULL, PRIMARY KEY(card_id, grade));
CREATE INDEX idx_graded_sales_card ON graded_sales(card_id);
-- Latest price per grade for what price_latest has no column for: every grader but PSA, plus PSA half
-- grades. In every tier, unlike graded_history. label '' = the grade as a whole, else a tier of a 10
-- ('pristine', 'gemMint', ...). as_of is price_latest's; last_sale is the newest dated sale, if known.
CREATE TABLE graded_price(card_id TEXT NOT NULL REFERENCES card(id), grade TEXT NOT NULL, label TEXT NOT NULL,
  usd REAL NOT NULL, sales_count INTEGER NOT NULL, last_sale TEXT, PRIMARY KEY(card_id, grade, label)) WITHOUT ROWID;
CREATE TABLE price_history_cond(card_id TEXT NOT NULL REFERENCES card(id), condition TEXT NOT NULL, date TEXT NOT NULL,
  raw_usd REAL NOT NULL, PRIMARY KEY(card_id, condition, date));
CREATE TABLE price_by_condition(card_id TEXT NOT NULL REFERENCES card(id), condition TEXT NOT NULL, usd REAL NOT NULL,
  sales_count INTEGER, as_of TEXT NOT NULL, PRIMARY KEY(card_id, condition));
CREATE INDEX idx_price_history_cond_card ON price_history_cond(card_id);
CREATE INDEX idx_price_by_condition_card ON price_by_condition(card_id);
CREATE TABLE price_by_variant(card_id TEXT NOT NULL REFERENCES card(id), printing TEXT NOT NULL, usd REAL NOT NULL,
  as_of TEXT NOT NULL, PRIMARY KEY(card_id, printing));
CREATE INDEX idx_price_by_variant_card ON price_by_variant(card_id);
CREATE TABLE price_matrix(card_id TEXT NOT NULL REFERENCES card(id), printing TEXT NOT NULL,
  condition TEXT NOT NULL, usd REAL NOT NULL, as_of TEXT NOT NULL,
  PRIMARY KEY(card_id, printing, condition));
CREATE INDEX idx_price_matrix_card ON price_matrix(card_id);
CREATE TABLE card_twin(card_id TEXT NOT NULL, twin_id TEXT NOT NULL, PRIMARY KEY(card_id, twin_id));
CREATE TABLE sealed_product(tcgplayer_id INTEGER PRIMARY KEY, name TEXT NOT NULL, set_id TEXT, product_type TEXT,
  market_usd REAL, low_usd REAL, as_of TEXT);
CREATE INDEX idx_sealed_product_set ON sealed_product(set_id);
`;

export function pickRepresentative(
  cardIds: string[],
  prices: Map<string, { rawUsd: number | null; rawEur: number | null; priced?: boolean }>,
  // `hasImage` must mirror the app's CardRecord.imageURL(): a card is displayable when it has a
  // TCGdex image_base OR a tcgplayer_id (TCGplayer CDN) OR a legacy image_url — NOT image_base alone.
  cards: Map<string, { number: string; hasImage: boolean }>,
): string | null {
  let bestUsd: { id: string; v: number } | null = null;
  let bestEur: { id: string; v: number } | null = null;
  for (const id of cardIds) {
    if (!cards.get(id)?.hasImage) continue; // never feature an imageless card as the cover
    const p = prices.get(id);
    if (p?.rawUsd != null && (!bestUsd || p.rawUsd > bestUsd.v)) bestUsd = { id, v: p.rawUsd };
    if (p?.rawEur != null && (!bestEur || p.rawEur > bestEur.v)) bestEur = { id, v: p.rawEur };
  }
  if (bestUsd) return bestUsd.id;
  if (bestEur) return bestEur.id;
  // Fallback for cards with no raw price: prefer one that still has SOME price (e.g. graded-only,
  // so it's in price_latest) over a genuinely unpriced sibling; then lowest card number with an image.
  const withImg = cardIds.filter((id) => cards.get(id)?.hasImage);
  const priced = withImg.filter((id) => prices.get(id)?.priced);
  const pool = priced.length ? priced : withImg;
  return pool.sort((a, b) => (parseInt(cards.get(a)!.number) || 0) - (parseInt(cards.get(b)!.number) || 0))[0] ?? null;
}

/// Re-pick every set's and Pokémon's `rep_card_id` against the FULLY ENRICHED db, run as the last
/// step of the nightly after `fill-overnight` has written PPT raw prices + the condition matrix.
/// buildCatalog picks reps from base prices only, so a chase card whose real value (e.g. a $350
/// SIR) lands during enrichment would never win the cover — a cheap base-priced sibling does.
/// Value here mirrors what the app displays (previewPrices): raw_usd, else Near-Mint, else the
/// best per-condition price; graded slabs are excluded. Image is still required via pickRepresentative.
export function recomputeRepresentatives(db: Database.Database): void {
  const psaOr = PSA_COLUMNS.map((c) => `pl.${c} IS NOT NULL`).join(" OR ");
  const cardRows = db.prepare(`
    SELECT c.id AS id, c.set_id AS setId, c.number AS number,
           CASE WHEN c.image_base IS NOT NULL OR c.tcgplayer_id IS NOT NULL OR c.image_url IS NOT NULL THEN 1 ELSE 0 END AS hasImage,
           pl.raw_usd AS rawUsd, pl.raw_eur AS rawEur,
           CASE WHEN pl.raw_usd IS NOT NULL OR pl.raw_eur IS NOT NULL OR ${psaOr} THEN 1 ELSE 0 END AS pricedLatest
    FROM card c LEFT JOIN price_latest pl ON pl.card_id = c.id`).all() as
    { id: string; setId: string; number: string; hasImage: number; rawUsd: number | null; rawEur: number | null; pricedLatest: number }[];
  const cond = db.prepare(`
    SELECT card_id AS id, MAX(usd) AS best, MAX(CASE WHEN condition = 'Near Mint' THEN usd END) AS nm
    FROM price_by_condition GROUP BY card_id`).all() as { id: string; best: number | null; nm: number | null }[];
  const condById = new Map(cond.map((r) => [r.id, r]));

  const prices = new Map<string, { rawUsd: number | null; rawEur: number | null; priced: boolean }>();
  const cards = new Map<string, { number: string; hasImage: boolean }>();
  const bySet = new Map<string, string[]>();
  for (const r of cardRows) {
    const c = condById.get(r.id);
    const usdVal = r.rawUsd ?? c?.nm ?? c?.best ?? null; // same precedence as previewPrices
    prices.set(r.id, { rawUsd: usdVal, rawEur: r.rawEur, priced: r.pricedLatest === 1 || c != null });
    cards.set(r.id, { number: r.number, hasImage: r.hasImage === 1 });
    (bySet.get(r.setId) ?? bySet.set(r.setId, []).get(r.setId)!).push(r.id);
  }
  const byDex = new Map<number, string[]>();
  for (const r of db.prepare("SELECT dex_id AS dex, card_id AS id FROM card_dex").all() as { dex: number; id: string }[]) {
    (byDex.get(r.dex) ?? byDex.set(r.dex, []).get(r.dex)!).push(r.id);
  }

  const upSet = db.prepare("UPDATE set_info SET rep_card_id = ? WHERE id = ?");
  const upMon = db.prepare("UPDATE pokemon SET rep_card_id = ? WHERE dex_id = ?");
  db.transaction(() => {
    for (const [setId, ids] of bySet) upSet.run(pickRepresentative(ids, prices, cards), setId);
    for (const [dex, ids] of byDex) upMon.run(pickRepresentative(ids, prices, cards), dex);
  })();
  // publishCatalog gzips the raw .sqlite file, so flush WAL into it before it reads bytes.
  db.pragma("wal_checkpoint(TRUNCATE)");
}

export function buildCatalog(input: CatalogInput, outPath: string): void {
  const db = new Database(outPath);
  db.pragma("journal_mode = WAL");
  db.exec(SCHEMA);

  const insSet = db.prepare("INSERT INTO set_info VALUES (?,?,?,?,?,?,?)");
  const insCard = db.prepare("INSERT INTO card VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)");
  const insText = db.prepare("INSERT INTO card_text (card_id, name, body) VALUES (?,?,?)");
  const insPrice = db.prepare(`INSERT INTO price_latest(card_id, raw_usd, raw_eur, ${PSA_COLUMNS.join(", ")}, as_of)
    VALUES (?,?,?,${PSA_COLUMNS.map(() => "?").join(",")},?)`);
  const insArt = db.prepare("INSERT INTO connected_art VALUES (?,?,?,?,?)");
  const insPokemon = db.prepare("INSERT INTO pokemon VALUES (?,?,?)");
  const insCardDex = db.prepare("INSERT INTO card_dex VALUES (?,?)");
  const insTwin = db.prepare("INSERT OR IGNORE INTO card_twin VALUES (?,?)");

  const allCardIds = new Set<string>();

  db.transaction(() => {
    // price/card lookup maps for representative selection — built as a no-DB-write pass so
    // set_info rows (which need rep_card_id) can be inserted before card rows, satisfying the
    // card.set_id -> set_info(id) foreign key (better-sqlite3 enforces FKs by default).
    const priceLookup = new Map<string, { rawUsd: number | null; rawEur: number | null; priced: boolean }>();
    const cardLookup = new Map<string, { number: string; hasImage: boolean }>();
    const cardIdsBySet = new Map<string, string[]>();
    const cardIdsByDex = new Map<number, string[]>();

    for (const [setId, cards] of input.cardsBySet) {
      for (const c of cards) {
        const pp = input.prices.get(c.id);
        const g = pp?.graded;
        const priced = c.rawUsd != null || c.rawEur != null ||
          (g != null && PSA_COLUMNS.some((col) => g[col] != null));
        priceLookup.set(c.id, { rawUsd: c.rawUsd, rawEur: c.rawEur, priced });
        // Mirror CardRecord.imageURL(): displayable via image_base OR tcgplayer_id OR image_url.
        cardLookup.set(c.id, { number: c.localId, hasImage: c.imageBase != null || pp?.tcgPlayerId != null || c.imageUrl != null });
        (cardIdsBySet.get(setId) ?? cardIdsBySet.set(setId, []).get(setId)!).push(c.id);
        for (const dex of input.dexByCard.get(c.id) ?? []) {
          (cardIdsByDex.get(dex) ?? cardIdsByDex.set(dex, []).get(dex)!).push(c.id);
        }
      }
    }

    for (const s of input.sets) {
      insSet.run(s.id, s.name, s.releaseDate, s.cardCountTotal, s.printedTotal ?? null, s.serie, pickRepresentative(cardIdsBySet.get(s.id) ?? [], priceLookup, cardLookup));
    }

    for (const [setId, cards] of input.cardsBySet) {
      for (const c of cards) {
        allCardIds.add(c.id);
        const p = input.prices.get(c.id);
        const psaVals = PSA_COLUMNS.map((col) => p?.graded[col] ?? null);
        const hasPrice = c.rawUsd != null || c.rawEur != null || psaVals.some((v) => v != null);
        insCard.run(c.id, setId, c.localId, c.name, c.hp, c.types.join(","), c.rarity, c.artist, c.imageBase, c.imageUrl ?? null, p?.tcgPlayerId ?? null,
          c.attacks?.length ? JSON.stringify(c.attacks) : null,
          c.detail ? JSON.stringify(c.detail) : null);
        insText.run(c.id, c.name, c.text);
        if (hasPrice) insPrice.run(c.id, c.rawUsd, c.rawEur, ...psaVals, input.asOf);
        for (const dex of input.dexByCard.get(c.id) ?? []) insCardDex.run(c.id, dex);
      }
    }

    for (const [a, b] of input.twins ?? []) {
      if (allCardIds.has(a) && allCardIds.has(b)) { insTwin.run(a, b); insTwin.run(b, a); }
    }

    for (const [dex, ids] of cardIdsByDex) {
      const name = input.pokemonNames.get(dex) ?? `#${dex}`;
      insPokemon.run(dex, name, pickRepresentative(ids, priceLookup, cardLookup));
    }

    for (const scene of input.scenes) {
      scene.cardIds.forEach((cardId, i) => {
        if (allCardIds.has(cardId)) insArt.run(scene.sceneId, scene.kind ?? "combined", scene.title, cardId, i);
      });
    }
  })();

  db.close();
}
