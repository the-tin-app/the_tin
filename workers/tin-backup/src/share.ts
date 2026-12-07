import type { Env } from "./index";

/// Living share links: `/share/<id>` holds ONE encrypted want or trade list.
///
/// ## What this endpoint can and cannot see
///
/// The app encrypts the list (AES-256-GCM) with a per-link key that lives only in the link's
/// `#fragment` — browsers never send a fragment, so the key never reaches this Worker, R2, or a
/// log. What arrives here is ciphertext under a random id. The operator, or anyone with the bucket,
/// cannot read a single card name. See `SHARING.md` for the wire format.
///
/// ## Who may do what
///
/// - **GET** is open: the recipient is usually in a browser without the app, so there is no App
///   Check token to give. Holding the id gets you ciphertext; only the fragment makes it readable.
/// - **PUT** needs App Check (only the real app uploads — the abuse gate from SYNC.md) AND the
///   link's write secret. The first PUT for an id stores SHA-256(secret) in the object's
///   customMetadata; every later PUT or DELETE must present a secret with the same hash. No
///   accounts, no identity: possession of the secret IS the ownership proof.
/// - **DELETE** needs the write secret but NOT App Check. Revoking must keep working on the day
///   Firebase or attestation is down — refusing to forget something is the wrong way to fail.
///
/// Deleting the object is the revocation: a link whose object is gone renders "no longer shared".
/// A lifecycle rule on the bucket (see SHARING.md) expires links the app has stopped refreshing,
/// so a phone dropped in a lake doesn't leave a list online forever.

/// 128-bit random id, base64url without padding.
const ID = /^[A-Za-z0-9_-]{22}$/;
/// 256-bit write secret, base64url without padding.
const SECRET = /^[A-Za-z0-9_-]{43}$/;
/// A wishlist of a few thousand cards gzips to well under this. Anything bigger is not a list.
export const MAX_SHARE_BYTES = 256 * 1024;
/// version(1) + nonce(12) + GCM tag(16): the smallest blob that could be a real one.
const MIN_SHARE_BYTES = 1 + 12 + 16;
const FORMAT_V1 = 0x01;

const CORS = {
  // Ciphertext is useless without the fragment, so there is nothing to protect by narrowing the
  // origin — and "*" keeps Pages preview deploys working against the production Worker.
  "access-control-allow-origin": "*",
  "access-control-allow-methods": "GET, OPTIONS",
  "access-control-expose-headers": "etag",
  "access-control-max-age": "86400",
};

function json(status: number, body: unknown, extra: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "x-robots-tag": "noindex", ...CORS, ...extra },
  });
}

async function sha256Hex(s: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/// Equal-length hex compare without an early exit.
function sameHash(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

/// Reads at most `max + 1` bytes so an oversized body is refused without buffering all of it.
async function readCapped(req: Request, max: number): Promise<Uint8Array | null> {
  if (!req.body) return new Uint8Array();
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > max) { await reader.cancel(); return null; }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let at = 0;
  for (const c of chunks) { out.set(c, at); at += c.byteLength; }
  return out;
}

export async function handleShare(
  req: Request,
  env: Env,
  verify: (token: string, env: Env) => Promise<boolean>,
): Promise<Response> {
  const id = new URL(req.url).pathname.slice("/share/".length);
  if (!ID.test(id)) return json(404, { error: "not_found" });
  const key = `share/${id}`;

  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });

  if (req.method === "GET") {
    const ifNoneMatch = req.headers.get("if-none-match");
    const obj = await env.SHARES.get(key, ifNoneMatch ? { onlyIf: { etagDoesNotMatch: ifNoneMatch.replaceAll('"', "") } } : undefined);
    if (!obj) return json(404, { error: "not_found" });
    const headers = {
      ...CORS,
      "content-type": "application/octet-stream",
      // Living: a recipient refreshing must see the latest upload, and a revoked link must stop
      // working, so nothing may serve a stale copy without asking. The ETag makes asking cheap.
      "cache-control": "no-cache",
      "x-robots-tag": "noindex",
      etag: obj.httpEtag,
    };
    // R2 returns the object WITHOUT a body when the onlyIf precondition fails, i.e. it matched.
    if (!("body" in obj) || !obj.body) return new Response(null, { status: 304, headers });
    return new Response(obj.body, { headers });
  }

  if (req.method !== "PUT" && req.method !== "DELETE") return json(405, { error: "method_not_allowed" });

  const secret = req.headers.get("X-Share-Write");
  if (!secret || !SECRET.test(secret)) return json(401, { error: "unauthenticated" });

  let body: Uint8Array | null = null;
  if (req.method === "PUT") {
    const token = req.headers.get("X-Firebase-AppCheck");
    if (!token || !(await verify(token, env))) return json(401, { error: "unauthenticated" });
    // Hook for the abuse-limits work (rate limit per caller). Optional binding: absent in tests
    // and until the namespace is configured.
    if (env.SHARE_LIMITER) {
      const caller = req.headers.get("cf-connecting-ip") ?? "unknown";
      const { success } = await env.SHARE_LIMITER.limit({ key: caller });
      if (!success) return json(429, { error: "rate_limited" });
    }
    const declared = Number(req.headers.get("content-length") ?? "0");
    if (declared > MAX_SHARE_BYTES) return json(413, { error: "too_large" });
    body = await readCapped(req, MAX_SHARE_BYTES);
    if (!body) return json(413, { error: "too_large" });
    if (body.byteLength < MIN_SHARE_BYTES || body[0] !== FORMAT_V1) return json(400, { error: "bad_format" });
  }

  const hash = await sha256Hex(secret);
  const existing = await env.SHARES.head(key);
  if (existing && !sameHash(existing.customMetadata?.wh ?? "", hash)) return json(403, { error: "forbidden" });

  if (req.method === "DELETE") {
    // Idempotent: a retry after a lost response, or a revoke of an already-expired link, succeeds.
    if (existing) await env.SHARES.delete(key);
    return new Response(null, { status: 204, headers: CORS });
  }

  await env.SHARES.put(key, body!, { customMetadata: { wh: hash } });
  return new Response(null, { status: 204, headers: CORS });
}
