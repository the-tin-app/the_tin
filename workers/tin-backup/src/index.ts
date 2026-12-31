import { verifyAppCheckToken } from "./appCheck";
import { COPY_ROUTE, handleShare } from "./share";
import { handleSync, type SyncEnv } from "./sync";
import { handlePush, type PushEnv } from "./push";
import type { ApnsEnv } from "./apns";
import type { LimitEnv } from "./shareLimits";
import { handleRates, type RatesDeps } from "./rates";
import { handleCatalogHealth } from "./catalogHealth";

export interface Env extends LimitEnv, SyncEnv, PushEnv, ApnsEnv {
  BUCKET: R2Bucket;
  /// Living share links — a separate, EU-jurisdiction bucket (SYNC.md, "Residency"), so the
  /// catalog bucket stays read-only from this Worker and user data never sits beside it.
  SHARES: R2Bucket;
  FIREBASE_PROJECT_NUMBER: string;
  FIREBASE_APP_ID: string;
}

const ALLOWED = /^(catalog|fingerprint)\/[A-Za-z0-9._\-\/]+$/;

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
}

/// Backup origin for the catalog tiers and the scanner pack. Verifies a Firebase App Check token
/// and streams the object — nothing else. Deliberately stateless: no D1, no KV, no device store,
/// and no shared secret with catalog-server. The NAS keeps its own App Attest chain; this is a
/// second, independent one, so a fresh install can still authenticate while the NAS is down.
///
/// ponytail: no revocation list — a stolen App Check token is good until it expires (~1h). The
/// bytes are public-by-construction catalog data, so that is an accepted ceiling. Add a KV
/// denylist only if it ever stops being theoretical.
export async function handle(
  req: Request,
  env: Env,
  verify: (token: string, env: Env) => Promise<boolean> = verifyAppCheckToken,
  // fetch is wrapped, not passed bare: called as deps.fetchFn(...) its `this` is the deps object,
  // and the Workers runtime throws "Illegal invocation" (every /rates was a 503 until 1.0.8's fix).
  ratesDeps: () => RatesDeps = () => ({ fetchFn: (input, init) => fetch(input, init), cache: caches.default, now: Date.now }),
): Promise<Response> {
  // The euro reference rate (rates.ts). Same App Check as the catalog; the request it makes to
  // the ECB carries nothing from this one.
  if (new URL(req.url).pathname === "/rates") {
    return handleRates(req, req.headers.get("X-Firebase-AppCheck"), (t) => verify(t, env), ratesDeps());
  }
  // Is the backup catalog still being refreshed? Public, for the production monitor. See catalogHealth.ts.
  if (new URL(req.url).pathname === "/health/catalog") return handleCatalogHealth(req, env);
  // Routed before the catalog's GET-only and App-Check-on-everything rules: a share's GET is
  // public by design, and its writes carry their own proof. See share.ts.
  if (new URL(req.url).pathname.startsWith("/share/")) return handleShare(req, env, verify);
  // Published copy records (COPIES.md §4): the share machinery under its own prefix and lifetime.
  if (new URL(req.url).pathname.startsWith("/copy/")) return handleShare(req, env, verify, COPY_ROUTE);
  // Encrypted sync (SYNC.md): opaque per-space objects, auth by a key-derived secret. See sync.ts.
  if (new URL(req.url).pathname.startsWith("/sync/")) return handleSync(req, env, verify);
  // Push price alerts (ALERTS.md): device-token registry and the nightly fan-out trigger.
  if (new URL(req.url).pathname.startsWith("/push/")) return handlePush(req, env, verify);

  if (req.method !== "GET") return json(405, { error: "method_not_allowed" });

  const token = req.headers.get("X-Firebase-AppCheck");
  if (!token || !(await verify(token, env))) return json(401, { error: "unauthenticated" });

  // Decode first, THEN match: an encoded "%2E%2E%2F" must not sneak past the allow-list.
  let path: string;
  try { path = decodeURIComponent(new URL(req.url).pathname.slice(1)); }
  catch { return json(404, { error: "not_found" }); }
  if (!ALLOWED.test(path) || path.includes("..")) return json(404, { error: "not_found" });

  const obj = await env.BUCKET.get(path);
  if (!obj) return json(404, { error: "not_found" });
  return new Response(obj.body, {
    headers: { "content-type": "application/octet-stream", "cache-control": "no-store" },
  });
}

export default { fetch: (req: Request, env: Env) => handle(req, env) };
