/// Abuse limits for the encrypted share-list path (PUT/GET/DELETE /share/<id>, see share.ts).
///
/// There are no accounts, and the server can't read the ciphertext, so nothing about the
/// *content* can tell abuse from use. What is left to bound is shape and rate: how big one
/// object can be, how fast anyone can write or read, and how long an untouched object lives.
/// Together those put a ceiling on the R2 bill (SYNC.md: "the real cost risk is abuse, not
/// growth") without adding identity. Everything here is a pure function over (req, env) so
/// share.ts can call it without this module owning the routes.
///
/// What this deliberately does NOT do: store anything. Rate limits use the Workers rate-limit
/// binding, whose counters are in-memory per Cloudflare location and expire within the period.
/// The client IP is used only as a counter key there; it is never written to R2 or logged.

export const SHARE_ID = /^[A-Za-z0-9_-]{22}$/;

/// Hard cap on one share object. A wanted or trade list is JSON, gzipped, then sealed; a
/// 3,000-card list compresses to well under 100 KB. 256 KiB leaves headroom for notes and
/// prices without letting the path be used as general file storage.
export const SHARE_MAX_BYTES = 256 * 1024;

/// Objects not rewritten for this long are gone. Every upload replaces the object, which
/// restarts its age, so a list that is still being edited never expires; an abandoned one
/// does. The R2 lifecycle rule (see README) deletes them; isExpired() hides them in the gap
/// before it runs, since lifecycle deletion can lag by up to a day.
export const SHARE_TTL_DAYS = 90;
const DAY_MS = 24 * 60 * 60 * 1000;

export interface LimitEnv {
  /// Per client IP, any write (create, update, delete). Bounds scripted bulk creation.
  SHARE_WRITE_IP_LIMITER?: RateLimit;
  /// Per share id, writes. The app debounces, so a living list re-uploads at most a few
  /// times a minute; anything faster is a loop or a script.
  SHARE_WRITE_ID_LIMITER?: RateLimit;
  /// Per client IP, reads. Recipients' browsers are unauthenticated, so this is the only
  /// bound on read operations (R2 class B ops are billed even though egress is free).
  SHARE_READ_IP_LIMITER?: RateLimit;
}

export function json(status: number, body: unknown, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", ...headers },
  });
}

const tooMany = () => json(429, { error: "rate_limited" }, { "retry-after": "60" });

function clientIp(req: Request): string {
  // Set by Cloudflare on every request to a Worker; absent only in tests/local dev.
  return req.headers.get("CF-Connecting-IP") ?? "unknown";
}

/// ponytail: a missing binding fails OPEN. The bindings are declared in wrangler.jsonc (and a
/// test pins that), so this only ever applies to unit tests and `wrangler dev` without them.
/// Failing closed would turn a config slip into "every share is broken" with no clue why.
async function over(limiter: RateLimit | undefined, key: string): Promise<boolean> {
  if (!limiter) return false;
  const { success } = await limiter.limit({ key });
  return !success;
}

export async function limitWrite(req: Request, env: LimitEnv, id: string): Promise<Response | null> {
  if (await over(env.SHARE_WRITE_IP_LIMITER, `ip:${clientIp(req)}`)) return tooMany();
  if (await over(env.SHARE_WRITE_ID_LIMITER, `id:${id}`)) return tooMany();
  return null;
}

export async function limitRead(req: Request, env: LimitEnv): Promise<Response | null> {
  return (await over(env.SHARE_READ_IP_LIMITER, `ip:${clientIp(req)}`)) ? tooMany() : null;
}

/// Reads the request body, refusing anything over `max` bytes without buffering past it.
/// Content-Length is checked first so an honest oversized upload is refused before a byte is
/// read, but it is not trusted: a chunked or lying body is counted as it streams.
export async function readCapped(req: Request, max = SHARE_MAX_BYTES): Promise<Uint8Array | Response> {
  const declared = req.headers.get("content-length");
  if (declared !== null && Number(declared) > max) return json(413, { error: "too_large", max });
  if (!req.body) return json(400, { error: "empty_body" });

  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > max) {
      await reader.cancel();
      return json(413, { error: "too_large", max });
    }
    chunks.push(value);
  }
  if (total === 0) return json(400, { error: "empty_body" });

  const out = new Uint8Array(total);
  let at = 0;
  for (const c of chunks) { out.set(c, at); at += c.byteLength; }
  return out;
}

export function isExpired(uploaded: Date, now: number = Date.now(), ttlDays: number = SHARE_TTL_DAYS): boolean {
  return now - uploaded.getTime() > ttlDays * DAY_MS;
}

/// Published copy records (`/copy/<id>`, COPIES.md §4) live much longer than share lists: a label
/// stuck on a slab should keep working for years. The app re-uploads a published record well
/// before this (`CopyPublishing.refreshAfter`), so only a record whose phone is gone expires.
export const COPY_TTL_DAYS = 400;

export function expiresAt(uploaded: Date): Date {
  return new Date(uploaded.getTime() + SHARE_TTL_DAYS * DAY_MS);
}

/// The whole gate for PUT /share/<id>, in cost order: cheap checks before the App Check
/// signature, and the body last, so a flood is turned away before it costs a JWKS lookup or
/// a buffered upload. Returns the body bytes, or the Response to send instead.
export async function guardUpload<E extends LimitEnv>(
  req: Request,
  env: E,
  id: string,
  verify: (token: string, env: E) => Promise<boolean>,
): Promise<Uint8Array | Response> {
  if (!SHARE_ID.test(id)) return json(404, { error: "not_found" });
  const limited = await limitWrite(req, env, id);
  if (limited) return limited;
  const token = req.headers.get("X-Firebase-AppCheck");
  if (!token || !(await verify(token, env))) return json(401, { error: "unauthenticated" });
  return readCapped(req);
}

/// The gate for DELETE /share/<id>: id and write rate limits only. Deliberately NO App Check:
/// the write secret is the proof, and revoking must keep working on a day attestation is down.
export async function guardDelete(req: Request, env: LimitEnv, id: string): Promise<Response | null> {
  if (!SHARE_ID.test(id)) return json(404, { error: "not_found" });
  return limitWrite(req, env, id);
}

/// The gate for GET /share/<id>, before the R2 read. Call isExpired() on the object after.
export async function guardRead(req: Request, env: LimitEnv, id: string): Promise<Response | null> {
  if (!SHARE_ID.test(id)) return json(404, { error: "not_found" });
  return limitRead(req, env);
}
