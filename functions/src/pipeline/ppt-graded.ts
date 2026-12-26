export type GradedHistoryMode = "timeseries" | "latest-only";
export interface GradedHistoryPoint { grade: string; date: string; usd: number; }

/** Coerce to a finite number (numeric strings included), else null. Sign-agnostic. */
function num(v: unknown): number | null {
  const n = typeof v === "string" ? Number(v) : (v as number);
  return typeof n === "number" && Number.isFinite(n) ? n : null;
}

/** First candidate that is a finite, strictly-positive number, else null. */
function firstPositive(...vals: unknown[]): number | null {
  for (const v of vals) {
    const n = num(v);
    if (n != null && n > 0) return n;
  }
  return null;
}

const DATE_KEY_RE = /^\d{4}-\d{2}-\d{2}/;

/** Latest graded snapshot from `ebay.salesByGrade`: `{ grade: latestPrice }`, where latestPrice
 *  is the first finite, positive value of smartMarketPrice.price, medianPrice, averagePrice. */
export function parseLatestGraded(ebay: unknown): Record<string, number | null> {
  const out: Record<string, number | null> = {};
  if (!ebay || typeof ebay !== "object") return out;
  const salesByGrade = (ebay as Record<string, unknown>).salesByGrade;
  if (!salesByGrade || typeof salesByGrade !== "object") return out;
  for (const [grade, stats] of Object.entries(salesByGrade as Record<string, any>)) {
    out[grade] = firstPositive(stats?.smartMarketPrice?.price, stats?.medianPrice, stats?.averagePrice);
  }
  return out;
}

/** Is there at least one dated (YYYY-MM-DD) per-grade point in `ebay.priceHistory` with a
 *  finite numeric `average`? */
export function detectGradedHistoryMode(ebay: unknown): GradedHistoryMode {
  if (ebay && typeof ebay === "object") {
    const priceHistory = (ebay as Record<string, unknown>).priceHistory;
    if (priceHistory && typeof priceHistory === "object") {
      for (const gradeVal of Object.values(priceHistory as Record<string, unknown>)) {
        if (!gradeVal || typeof gradeVal !== "object") continue;
        for (const [dateKey, point] of Object.entries(gradeVal as Record<string, unknown>)) {
          if (DATE_KEY_RE.test(dateKey) && point && typeof point === "object" && num((point as any).average) != null) {
            return "timeseries";
          }
        }
      }
    }
  }
  return "latest-only";
}

/** Flatten `ebay.priceHistory[grade][date].average` to points, for every dated point with a
 *  finite, strictly-positive `average`. */
export function parseGradedHistory(ebay: unknown): GradedHistoryPoint[] {
  const out: GradedHistoryPoint[] = [];
  if (!ebay || typeof ebay !== "object") return out;
  const priceHistory = (ebay as Record<string, unknown>).priceHistory;
  if (!priceHistory || typeof priceHistory !== "object") return out;
  for (const [grade, gradeVal] of Object.entries(priceHistory as Record<string, unknown>)) {
    if (!gradeVal || typeof gradeVal !== "object") continue;
    for (const [dateKey, point] of Object.entries(gradeVal as Record<string, unknown>)) {
      if (!DATE_KEY_RE.test(dateKey) || !point || typeof point !== "object") continue;
      const usd = firstPositive((point as any).average);
      if (usd != null) out.push({ grade, date: dateKey.slice(0, 10), usd });
    }
  }
  return out;
}

export interface GradedSale { grade: string; salesCount: number; confidence: string | null }

/** How many real eBay sales back each graded price, plus PPT's smartMarketPrice confidence
 *  ("low"/"high") when present. Grade keys verbatim (psa10/cgc9/ace10/...). Grades with no
 *  positive count are dropped — a count is the whole point of the row. */
export function parseGradedSales(ebay: unknown): GradedSale[] {
  const out: GradedSale[] = [];
  if (!ebay || typeof ebay !== "object") return out;
  const salesByGrade = (ebay as Record<string, unknown>).salesByGrade;
  if (!salesByGrade || typeof salesByGrade !== "object") return out;
  for (const [grade, stats] of Object.entries(salesByGrade as Record<string, any>)) {
    const n = num(stats?.count);
    if (n == null || n <= 0) continue;
    const conf = stats?.smartMarketPrice?.confidence;
    out.push({ grade, salesCount: Math.trunc(n), confidence: typeof conf === "string" ? conf : null });
  }
  return out;
}

export interface GradedPrice {
  grade: string;          // PPT key verbatim: "tag10", "cgc9_5", "psa8_5"
  label: string;          // "" = the grade as a whole; else the grader's own tier of a 10 ("pristine", …)
  usd: number; salesCount: number;
  lastSale: string | null; // newest dated sale PPT returned for the grade; tiers carry no dates
}

/** Company + whole or half grade. PPT once let listing-title decimals through ("psa9_69"). */
const GRADE_KEY_RE = /^([a-z]+)(10|[1-9])(_5)?$/;
/** A 10's tiers, read by PPT from listing titles. "unlabeled" is left out: it names no tier. */
const TIERS = ["perfect", "blackLabel", "pristine", "gemMint"];

/** Tonight's price for every grade `price_latest` has no column for: all graders but PSA, plus PSA
 *  half grades. Same figure the psaN columns get (`parseLatestGraded`), so a TAG 10 and a PSA 10 are
 *  priced alike, with two differences: a grade needs at least one real sale behind it, and where PPT
 *  flags its smart price as an outlier the median goes first, as its docs ask.
 *  A cgc10/sgc10/tag10 price covers every tier of 10 together; `label` rows split them where PPT can. */
export function parseGradedPrices(ebay: unknown): GradedPrice[] {
  const out: GradedPrice[] = [];
  if (!ebay || typeof ebay !== "object") return out;
  const { salesByGrade, priceHistory, smartPriceOutlierByGrade } = ebay as Record<string, any>;
  if (!salesByGrade || typeof salesByGrade !== "object") return out;
  const add = (grade: string, label: string, stats: any, outlier: boolean, lastSale: string | null) => {
    const n = num(stats?.count);
    if (n == null || n < 1) return;
    const smart = stats?.smartMarketPrice?.price;
    const usd = outlier ? firstPositive(stats?.medianPrice, smart, stats?.averagePrice)
                        : firstPositive(smart, stats?.medianPrice, stats?.averagePrice);
    if (usd != null) out.push({ grade, label, usd, salesCount: Math.trunc(n), lastSale });
  };
  for (const [grade, stats] of Object.entries(salesByGrade as Record<string, any>)) {
    const m = GRADE_KEY_RE.exec(grade);
    if (!m || (m[2] === "10" && m[3])) continue;
    if (m[1] === "psa" && !m[3]) continue; // whole PSA grades live in price_latest
    const outlier = smartPriceOutlierByGrade?.[grade] === true;
    const dates = Object.keys(priceHistory?.[grade] ?? {}).filter((d) => DATE_KEY_RE.test(d)).sort();
    add(grade, "", stats, outlier, dates.at(-1)?.slice(0, 10) ?? null);
    for (const tier of TIERS) add(grade, tier, stats?.labels?.[tier], false, null);
  }
  return out;
}
