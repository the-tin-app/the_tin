import { readCapped } from "./shareLimits";

/// Encrypted sync (SYNC.md): `/sync/<space>/…` holds one person's tin as opaque, end-to-end
/// encrypted objects. The Worker stores and lists bytes; it cannot read, merge or coordinate.
///
/// ## What this endpoint can and cannot see
///
/// - **space** is 32 bytes derived on the phone from the sync key (HKDF, "space" label). It maps
///   to no person and no device; the server never issues it.
/// - **object names** are `seg/<device>/<seq>` (append-only change segments) and `snap/<device>`
///   (that device's compacted snapshot). `<device>` is 16 random bytes per install. So the server
///   learns how many installs share a space, how often each writes, and the sizes — never a card.
/// - **bodies** are AES-256-GCM under a key that never leaves the phones (wire format in
///   `ios/TheTin/Sources/Sync/SyncCrypto.swift`). Format byte 0x01 is the only thing checked.
///
/// ## Who may do what
///
/// No accounts. The phone derives a second secret, the **auth** value (HKDF, "auth" label), and
/// sends it as `X-Sync-Auth`. The first write to a space stores SHA-256(auth) in a marker object;
/// every later request must match it. Possession of the key IS the proof — the "sign a challenge"
/// idea in SYNC.md, without the extra round trip.
///
/// - **PUT** needs App Check too (only the real app writes: the abuse gate) plus the quotas below.
/// - **GET** (list, object) needs only auth. Reads come from the app, but must keep working when
///   attestation is down — the data is the user's own.
/// - **DELETE** (one object, or the whole space) needs only auth, for the same reason as share
///   revocation: forgetting must never depend on Firebase being up. `DELETE /sync/<space>` is the
///   in-app "Delete my cloud data".

const SPACE = /^[A-Za-z0-9_-]{43}$/;
const AUTH = /^[A-Za-z0-9_-]{43}$/;
const DEVICE = "[A-Za-z0-9_-]{22}";
const SEG = new RegExp(`^seg/${DEVICE}/\\d{10}$`);
const SNAP = new RegExp(`^snap/${DEVICE}$`);
const FORMAT_V1 = 0x01;
const MIN_BYTES = 1 + 12 + 16;

/// Abuse limits (SYNC.md "the real cost risk is abuse, not growth"). These are the open
/// "quota numbers" in SYNC.md — first guesses sized from the ~500 KB-per-tin estimate there,
/// for Tomas to confirm.
export const SYNC_SEGMENT_MAX_BYTES = 512 * 1024;
export const SYNC_SNAPSHOT_MAX_BYTES = 4 * 1024 * 1024;
export const SYNC_SPACE_MAX_BYTES = 32 * 1024 * 1024;
export const SYNC_SPACE_MAX_OBJECTS = 500;

export interface SyncEnv {
  /// EU-jurisdiction bucket `tin-sync`. Optional: until it exists the binding stays commented out
  /// in wrangler.jsonc and every /sync route answers 503, rather than a placeholder failing deploy.
  SYNC?: R2Bucket;
  SYNC_WRITE_IP_LIMITER?: RateLimit;
  SYNC_WRITE_SPACE_LIMITER?: RateLimit;
  SYNC_READ_SPACE_LIMITER?: RateLimit;
}

function json(status: number, body: unknown, extra: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store", ...extra },
  });
}

const tooMany = () => json(429, { error: "rate_limited" }, { "retry-after": "60" });

async function over(limiter: RateLimit | undefined, key: string): Promise<boolean> {
  // Fails open when the binding is absent, like shareLimits.ts: tests and bare `wrangler dev`.
  if (!limiter) return false;
  return !(await limiter.limit({ key })).success;
}

async function sha256Hex(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function sameHash(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

/// Every object in a space, the owner marker excluded. Paged: R2 lists at most 1000 per call.
async function listSpace(bucket: R2Bucket, space: string): Promise<R2Object[]> {
  const prefix = `sync/${space}/o/`;
  const out: R2Object[] = [];
  let cursor: string | undefined;
  do {
    const page = await bucket.list({ prefix, cursor });
    out.push(...page.objects);
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  return out;
}

export async function handleSync<E extends SyncEnv>(
  req: Request,
  env: E,
  verify: (token: string, env: E) => Promise<boolean>,
): Promise<Response> {
  const bucket = env.SYNC;
  if (!bucket) return json(503, { error: "sync_not_configured" });

  // /sync/<space>[/o/<name>]  — decoded first so an encoded "../" cannot slip past the patterns.
  let rest: string;
  try { rest = decodeURIComponent(new URL(req.url).pathname.slice("/sync/".length)); }
  catch { return json(404, { error: "not_found" }); }
  const slash = rest.indexOf("/");
  const space = slash < 0 ? rest : rest.slice(0, slash);
  const tail = slash < 0 ? "" : rest.slice(slash + 1);
  if (!SPACE.test(space)) return json(404, { error: "not_found" });
  let name: string | null = null;
  if (tail !== "") {
    if (!tail.startsWith("o/")) return json(404, { error: "not_found" });
    name = tail.slice(2);
    if (!SEG.test(name) && !SNAP.test(name)) return json(404, { error: "not_found" });
  }

  const auth = req.headers.get("X-Sync-Auth");
  if (!auth || !AUTH.test(auth)) return json(401, { error: "unauthenticated" });

  const isWrite = req.method === "PUT" || req.method === "DELETE";
  if (!isWrite && req.method !== "GET") return json(405, { error: "method_not_allowed" });
  if (req.method === "PUT" && name === null) return json(405, { error: "method_not_allowed" });

  // Rate limits before anything that costs an R2 op or a JWKS fetch.
  const ip = req.headers.get("CF-Connecting-IP") ?? "unknown";
  if (isWrite) {
    if (await over(env.SYNC_WRITE_IP_LIMITER, `ip:${ip}`)) return tooMany();
    if (await over(env.SYNC_WRITE_SPACE_LIMITER, `space:${space}`)) return tooMany();
  } else if (await over(env.SYNC_READ_SPACE_LIMITER, `space:${space}`)) return tooMany();

  if (req.method === "PUT") {
    const token = req.headers.get("X-Firebase-AppCheck");
    if (!token || !(await verify(token, env))) return json(401, { error: "unauthenticated" });
  }

  const ownerKey = `sync/${space}/owner`;
  const hash = await sha256Hex(auth);
  const owner = await bucket.head(ownerKey);
  if (owner && !sameHash(owner.customMetadata?.wh ?? "", hash)) return json(403, { error: "forbidden" });

  if (req.method === "GET") {
    if (!owner) return json(404, { error: "not_found" });
    if (name === null) {
      const objects = (await listSpace(bucket, space)).map((o) => ({
        name: o.key.slice(`sync/${space}/o/`.length),
        size: o.size,
        etag: o.etag,
        uploaded: o.uploaded.toISOString(),
      }));
      return json(200, { objects });
    }
    const obj = await bucket.get(`sync/${space}/o/${name}`);
    if (!obj) return json(404, { error: "not_found" });
    return new Response(obj.body, {
      headers: { "content-type": "application/octet-stream", "cache-control": "no-store", etag: obj.httpEtag },
    });
  }

  if (req.method === "DELETE") {
    // Idempotent: deleting what is already gone succeeds, so a retried wipe never reports failure.
    if (!owner) return new Response(null, { status: 204 });
    if (name !== null) {
      await bucket.delete(`sync/${space}/o/${name}`);
      return new Response(null, { status: 204 });
    }
    const keys = (await listSpace(bucket, space)).map((o) => o.key);
    for (let i = 0; i < keys.length; i += 1000) await bucket.delete(keys.slice(i, i + 1000));
    await bucket.delete(ownerKey);   // last: a wipe interrupted midway can be retried with the same auth
    return new Response(null, { status: 204 });
  }

  // PUT /sync/<space>/o/<name>
  const isSeg = SEG.test(name!);
  const body = await readCapped(req, isSeg ? SYNC_SEGMENT_MAX_BYTES : SYNC_SNAPSHOT_MAX_BYTES);
  if (body instanceof Response) return body;
  if (body.byteLength < MIN_BYTES || body[0] !== FORMAT_V1) return json(400, { error: "bad_format" });

  const key = `sync/${space}/o/${name}`;
  const existing = owner ? await listSpace(bucket, space) : [];
  const current = existing.find((o) => o.key === key);
  // Segments are append-only: a device never rewrites one, and nobody rewrites another's.
  // A retry after a lost response gets 409; the client treats 409 on its own next seq as
  // "already stored" and moves on (it wrote those bytes itself, so they are the same ops).
  if (isSeg && current) return json(409, { error: "exists" });
  const bytesAfter = existing.reduce((n, o) => n + o.size, 0) - (current?.size ?? 0) + body.byteLength;
  const countAfter = existing.length + (current ? 0 : 1);
  if (bytesAfter > SYNC_SPACE_MAX_BYTES || countAfter > SYNC_SPACE_MAX_OBJECTS) {
    return json(507, { error: "quota_exceeded", maxBytes: SYNC_SPACE_MAX_BYTES, maxObjects: SYNC_SPACE_MAX_OBJECTS });
  }

  if (!owner) await bucket.put(ownerKey, new Uint8Array(0), { customMetadata: { wh: hash } });
  await bucket.put(key, body);
  return new Response(null, { status: 204 });
}
