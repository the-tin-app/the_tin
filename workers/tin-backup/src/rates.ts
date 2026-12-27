/// GET /rates — the euro reference rate the app converts prices with (euro/dollar switch).
///
/// The source is the European Central Bank's daily reference rates (eurofxref-daily.xml), published
/// once per working day around 16:00 CET. This Worker:
///
/// - asks the bank at most once per FRESH_MS per isolate/colo, with one fixed request: no header,
///   query, address or anything else from the phone is passed on;
/// - checks the number is sane (a plausible USD-per-EUR rate, a real date, not from the future);
/// - keeps the last good answer in the Cache API for LAST_GOOD_S, and serves it, marked `stale`,
///   when the bank is down or answers with something that fails the checks;
/// - returns USD per EUR with the bank's date and the credit the ECB asks for.
///
/// Behind the same App Check as the catalog: it is public data, but an unauthenticated endpoint
/// that makes outbound requests is a free amplifier.
export const ECB_URL = "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml";
export const SOURCE = "Source: ECB statistics";
/// "A few hours": the bank publishes once a day, so this only bounds how late a new day shows up.
export const FRESH_MS = 4 * 60 * 60 * 1000;
/// How long a last good answer may stand in while the bank is down.
export const LAST_GOOD_S = 30 * 24 * 60 * 60;
/// The Cache API needs a URL key. Never fetched; it only names the stored answer.
const CACHE_KEY = "https://rates.internal/usd-per-eur";
/// EUR/USD has lived between ~0.82 (2000) and ~1.60 (2008) since the euro began. Wide margins
/// either side: this catches a parse gone wrong (a different currency's rate, a misplaced
/// decimal), not a real market move.
const MIN_RATE = 0.5, MAX_RATE = 2.5;

export interface Rate {
  usdPerEur: number;
  date: string;      // the bank's reference date, YYYY-MM-DD
  source: string;
  fetchedAt: number; // ms since epoch, when this Worker got it from the bank
}

export interface RatesDeps {
  fetchFn: typeof fetch;
  cache: Pick<Cache, "match" | "put">;
  now: () => number;
}

/// Parse and check the bank's XML. Returns null for anything that isn't a sane USD rate.
export function parseEcb(xml: string, now: number): { usdPerEur: number; date: string } | null {
  const date = /<Cube\s+time=['"](\d{4}-\d{2}-\d{2})['"]/.exec(xml)?.[1];
  const raw = /<Cube\s+currency=['"]USD['"]\s+rate=['"]([0-9.]+)['"]/.exec(xml)?.[1];
  if (!date || !raw) return null;
  const usdPerEur = Number(raw);
  if (!Number.isFinite(usdPerEur) || usdPerEur < MIN_RATE || usdPerEur > MAX_RATE) return null;
  const day = Date.parse(`${date}T00:00:00Z`);
  // A real calendar date (Date.parse rolls "2026-02-31" over; the round trip catches it), and not
  // more than a day ahead of us (the bank's date is CET; a day covers every timezone gap).
  if (Number.isNaN(day) || new Date(day).toISOString().slice(0, 10) !== date) return null;
  if (day > now + 24 * 60 * 60 * 1000) return null;
  return { usdPerEur, date };
}

let memo: Rate | null = null;
/// Tests only: forget the isolate's copy.
export function resetRatesMemo() { memo = null; }

async function lastGood(cache: RatesDeps["cache"]): Promise<Rate | null> {
  const hit = await cache.match(CACHE_KEY);
  if (!hit) return null;
  try { return (await hit.json()) as Rate; } catch { return null; }
}

async function fromBank(deps: RatesDeps): Promise<Rate | null> {
  try {
    // A fresh Request with nothing but the URL: no client headers, no cookies, no body.
    const res = await deps.fetchFn(ECB_URL, { method: "GET", headers: { accept: "application/xml" } });
    if (!res.ok) { console.error(`rates: the ECB answered ${res.status}`); return null; }
    const parsed = parseEcb(await res.text(), deps.now());
    if (!parsed) console.error("rates: the ECB file had no sane USD rate");
    return parsed ? { ...parsed, source: SOURCE, fetchedAt: deps.now() } : null;
  } catch (err) {
    // Only the error itself: nothing from the phone's request reaches this function.
    console.error("rates: fetching the ECB file failed:", err instanceof Error ? `${err.name}: ${err.message}` : String(err));
    return null;
  }
}

export async function currentRate(deps: RatesDeps): Promise<{ rate: Rate; stale: boolean } | null> {
  const now = deps.now();
  if (memo && now - memo.fetchedAt < FRESH_MS) return { rate: memo, stale: false };
  const stored = memo ?? await lastGood(deps.cache);
  if (stored && now - stored.fetchedAt < FRESH_MS) { memo = stored; return { rate: stored, stale: false }; }

  const fresh = await fromBank(deps);
  if (fresh) {
    memo = fresh;
    await deps.cache.put(CACHE_KEY, new Response(JSON.stringify(fresh), {
      headers: { "content-type": "application/json", "cache-control": `max-age=${LAST_GOOD_S}` },
    }));
    return { rate: fresh, stale: false };
  }
  // The bank is down or sent something insane: the last good answer, said to be old.
  return stored ? { rate: stored, stale: true } : null;
}

function json(status: number, body: unknown, cache = "no-store"): Response {
  return new Response(JSON.stringify(body), {
    status, headers: { "content-type": "application/json", "cache-control": cache },
  });
}

export async function handleRates(
  req: Request,
  token: string | null,
  verify: (token: string) => Promise<boolean>,
  deps: RatesDeps,
): Promise<Response> {
  if (req.method !== "GET") return json(405, { error: "method_not_allowed" });
  if (!token || !(await verify(token))) return json(401, { error: "unauthenticated" });
  const got = await currentRate(deps);
  if (!got) return json(503, { error: "rate_unavailable" });
  const { rate, stale } = got;
  return json(200, { usdPerEur: rate.usdPerEur, date: rate.date, source: rate.source, stale },
              "private, max-age=3600");
}
