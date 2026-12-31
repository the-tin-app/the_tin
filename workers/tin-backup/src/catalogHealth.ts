import { limitRead, type LimitEnv } from "./shareLimits";

/// The nightly job rewrites the manifest every night, so its upload time is the backup's age.
export const MANIFEST_KEY = "catalog/manifest.json";
/// Three missed nights. Must stay well under the bucket's 21-day expiry on catalog/ (README): past
/// that, R2 deletes the current catalog too and the backup is empty.
export const MAX_AGE_HOURS = 72;

/// GET /health/catalog: 200 while the backup catalog is being refreshed, 503 once it is missing or
/// older than MAX_AGE_HOURS. Public, because .github/workflows/monitor.yml holds no secrets; it gives
/// away only when the manifest was last uploaded. One R2 HEAD per call, rate limited per IP.
export async function handleCatalogHealth(
  req: Request, env: LimitEnv & { BUCKET: R2Bucket }, now: number = Date.now(),
): Promise<Response> {
  if (req.method !== "GET") return reply(405, { ok: false, error: "method_not_allowed" });
  const limited = await limitRead(req, env);
  if (limited) return limited;

  const manifest = await env.BUCKET.head(MANIFEST_KEY);
  if (!manifest) return reply(503, { ok: false, error: "missing" });
  const ageHours = Math.floor((now - manifest.uploaded.getTime()) / 3_600_000);
  const ok = ageHours <= MAX_AGE_HOURS;
  return reply(ok ? 200 : 503, { ok, uploaded: manifest.uploaded.toISOString(), ageHours });
}

function reply(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status, headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}
