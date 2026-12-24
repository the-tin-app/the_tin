import type { Env } from "./index";
import { COPY_TTL_DAYS, SHARE_TTL_DAYS, guardDelete, guardRead, guardUpload, isExpired } from "./shareLimits";

/// One living-object route. Share lists and published copy records are the same thing — an
/// encrypted blob under a random id, owned by a write secret — differing only in where they are
/// stored and how long an untouched one lives (the R2 lifecycle rule is per prefix).
export interface LiveRoute { path: string; prefix: string; ttlDays: number }
export const SHARE_ROUTE: LiveRoute = { path: "/share/", prefix: "share/", ttlDays: SHARE_TTL_DAYS };
/// Published copy records (COPIES.md §4): a separate prefix so the 90-day share lifecycle rule
/// never touches them. Readable only with the key printed in the label's QR fragment.
export const COPY_ROUTE: LiveRoute = { path: "/copy/", prefix: "copy/", ttlDays: COPY_TTL_DAYS };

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
/// Size, rate and expiry limits live in shareLimits.ts.
export { SHARE_MAX_BYTES as MAX_SHARE_BYTES } from "./shareLimits";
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

/// The limit guards answer without CORS; a browser can't read a 429 or 404 it isn't allowed to see.
function withCors(res: Response): Response {
  const out = new Response(res.body, res);
  for (const [k, v] of Object.entries(CORS)) out.headers.set(k, v);
  out.headers.set("x-robots-tag", "noindex");
  return out;
}

export async function handleShare(
  req: Request,
  env: Env,
  verify: (token: string, env: Env) => Promise<boolean>,
  route: LiveRoute = SHARE_ROUTE,
): Promise<Response> {
  const id = new URL(req.url).pathname.slice(route.path.length);
  if (!ID.test(id)) return json(404, { error: "not_found" });
  const key = `${route.prefix}${id}`;

  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });

  if (req.method === "GET") {
    const refused = await guardRead(req, env, id);
    if (refused) return withCors(refused);
    const ifNoneMatch = req.headers.get("if-none-match");
    const obj = await env.SHARES.get(key, ifNoneMatch ? { onlyIf: { etagDoesNotMatch: ifNoneMatch.replaceAll('"', "") } } : undefined);
    // Lifecycle deletion can lag up to a day past the TTL; don't serve in that gap.
    if (!obj || isExpired(obj.uploaded, Date.now(), route.ttlDays)) return json(404, { error: "not_found" });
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
    // Rate limits, App Check, then the size-capped body read — cheapest refusal first.
    const guarded = await guardUpload(req, env, id, verify);
    if (guarded instanceof Response) return withCors(guarded);
    body = guarded;
    if (body.byteLength < MIN_SHARE_BYTES || body[0] !== FORMAT_V1) return json(400, { error: "bad_format" });
  } else {
    const refused = await guardDelete(req, env, id);
    if (refused) return withCors(refused);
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
