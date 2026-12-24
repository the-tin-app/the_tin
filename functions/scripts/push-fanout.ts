/**
 * Step 8 of the nightly: tell the tin-backup Worker "catalog vN is live" so it sends the silent
 * pushes behind push price alerts (ALERTS.md). Runs AFTER the tiers are published and served, so a
 * woken phone finds the new delta. The push is content-free; the phones check their own targets.
 *
 * No-op unless both PUSH_FANOUT_URL (e.g. https://backupthetin.reyes.ai/push/fanout) and
 * PUSH_TRIGGER_SECRET are set. Never throws into the pipeline: a failed push night is a missed
 * alert day, not a failed catalog — the nightly shell treats a non-zero exit as a warning.
 * The secret is read from the environment only and is never printed.
 */
export type FanoutFetch = (url: string, init: { method: string; headers: Record<string, string>; body: string }) =>
  Promise<{ ok: boolean; status: number; json: () => Promise<unknown> }>;

/// `skipped`: sandbox (Xcode build) tokens a Production-only APNs key can't reach; kept, not sent.
export interface FanoutResult { sent: number; pruned: number; retried: number; skipped: number; pages: number; complete: boolean }

export async function fanout(opts: {
  url: string; secret: string; version: number; fetchFn: FanoutFetch; maxPages?: number; log?: (m: string) => void;
}): Promise<FanoutResult> {
  const { url, secret, version, fetchFn, maxPages = 400, log = () => {} } = opts;
  const total: FanoutResult = { sent: 0, pruned: 0, retried: 0, skipped: 0, pages: 0, complete: false };
  let cursor: string | undefined;
  while (total.pages < maxPages) {
    const res = await fetchFn(url, {
      method: "POST",
      headers: { authorization: `Bearer ${secret}`, "content-type": "application/json" },
      body: JSON.stringify({ version, ...(cursor ? { cursor } : {}) }),
    });
    // 502 = APNs refused our key, 401 = wrong secret, 503 = Worker not set up: none improve on retry.
    if (!res.ok) throw new Error(`push fanout page ${total.pages + 1} failed: HTTP ${res.status}`);
    const page = (await res.json()) as { sent: number; pruned: number; retried: number; skipped?: number; next: string | null };
    total.pages++; total.sent += page.sent; total.pruned += page.pruned; total.retried += page.retried;
    total.skipped += page.skipped ?? 0;
    log(`page ${total.pages}: sent ${page.sent}, pruned ${page.pruned}, retried ${page.retried}, skipped ${page.skipped ?? 0}`);
    if (!page.next) { total.complete = true; return total; }
    cursor = page.next;
  }
  return total; // hit maxPages: stop rather than loop forever on a misbehaving cursor
}

async function main() {
  const url = process.env.PUSH_FANOUT_URL;
  const secret = process.env.PUSH_TRIGGER_SECRET;
  const version = Number(process.argv[2]);
  if (!url || !secret) { console.log("PUSH_FANOUT_URL / PUSH_TRIGGER_SECRET not set — push price alerts SKIPPED"); return; }
  if (!Number.isInteger(version) || version < 1) throw new Error(`bad catalog version: ${process.argv[2]}`);
  const r = await fanout({ url, secret, version, fetchFn: fetch as unknown as FanoutFetch, log: (m) => console.log(`[push] ${m}`) });
  console.log(`push fanout v${version}: ${r.sent} sent, ${r.pruned} pruned, ${r.retried} to retry, ${r.skipped} sandbox skipped over ${r.pages} page(s)${r.complete ? "" : " — INCOMPLETE"}`);
  if (!r.complete) process.exit(1);
}

if (require.main === module) {
  main().catch((e) => { console.error("push fanout failed:", (e as Error).message); process.exit(1); });
}
