import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";

export const CARDMARKET_GUIDE_URL = "https://downloads.s3.cardmarket.com/productCatalog/priceGuide/price_guide_6.json";

export interface EurPrices { eur: Map<number, number>; createdAt: string | null; fresh: boolean }

function parseGuide(data: any): Pick<EurPrices, "eur" | "createdAt"> {
  if (data?.version !== 1) throw new Error(`Cardmarket price guide version ${data?.version} !== 1 — refusing (shape unverified)`);
  const eur = new Map<number, number>();
  for (const pg of data.priceGuides ?? []) {
    if (typeof pg.idProduct === "number" && typeof pg.trend === "number" && pg.trend > 0) eur.set(pg.idProduct, pg.trend);
  }
  if (eur.size === 0) throw new Error("Cardmarket price guide has no prices");
  return { eur, createdAt: typeof data.createdAt === "string" ? data.createdAt : null };
}

/**
 * Tonight's euro prices, idProduct → trend. One request a night.
 *
 * The saved copy is only the fallback for a night Cardmarket can't be reached. It used to be the
 * first choice, with no expiry, and the nightly's cache outlives its container: `raw_eur` stopped
 * moving on the day the file was first saved (v174 → v175: 8,676 dollar prices changed, 0 euro).
 *
 * A download replaces the saved copy only if it reads as a guide with at least half as many prices,
 * so a cut-short or emptied file can't wipe the euro column.
 */
export async function loadEurPrices(file: string, download: () => Promise<unknown>): Promise<EurPrices> {
  let saved: Pick<EurPrices, "eur" | "createdAt"> | null = null;
  let savedError: unknown;
  if (existsSync(file)) {
    try { saved = parseGuide(JSON.parse(readFileSync(file, "utf8"))); } catch (e) { savedError = e; }
  }
  try {
    const data = await download();
    const guide = parseGuide(data);
    if (saved && guide.eur.size * 2 < saved.eur.size) {
      throw new Error(`only ${guide.eur.size} prices, the saved copy has ${saved.eur.size}`);
    }
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(`${file}.tmp`, JSON.stringify(data));
    renameSync(`${file}.tmp`, file);
    return { ...guide, fresh: true };
  } catch (e) {
    if (!saved) throw savedError ?? e;
    console.warn(`  ⚠️ STALE EUR: no new Cardmarket guide (${(e as Error).message}), using the one from ${saved.createdAt ?? "an unknown date"}`);
    return { ...saved, fresh: false };
  }
}
