import { describe, it, expect } from "vitest";
import { handle, type Env } from "../src/index";
import { MAX_SHARE_BYTES } from "../src/share";

const yes = async () => true;
const no = async () => false;

/// In-memory stand-in for the R2 surface share.ts uses: get (with onlyIf etag), head, put, delete.
function fakeBucket() {
  const objects = new Map<string, { bytes: Uint8Array; meta: Record<string, string>; etag: string; uploaded: Date }>();
  let n = 0;
  return {
    objects,
    get: async (key: string, opts?: { onlyIf?: { etagDoesNotMatch?: string } }) => {
      const o = objects.get(key);
      if (!o) return null;
      const meta = { httpEtag: `"${o.etag}"`, etag: o.etag, customMetadata: o.meta, uploaded: o.uploaded };
      if (opts?.onlyIf?.etagDoesNotMatch === o.etag) return meta; // precondition failed → no body
      return { ...meta, body: new Blob([o.bytes]).stream() };
    },
    head: async (key: string) => {
      const o = objects.get(key);
      return o ? { customMetadata: o.meta, etag: o.etag } : null;
    },
    put: async (key: string, bytes: Uint8Array, opts: { customMetadata: Record<string, string> }) => {
      objects.set(key, { bytes, meta: opts.customMetadata, etag: `e${++n}`, uploaded: new Date() });
    },
    delete: async (key: string) => { objects.delete(key); },
  };
}

const ID = "AAAAAAAAAAAAAAAAAAAAAA";           // 22 chars
const SECRET = "s".repeat(43);
const OTHER = "o".repeat(43);
const blob = (n = 64) => { const b = new Uint8Array(n); b[0] = 1; return b; };

function envWith(bucket = fakeBucket()) {
  return { env: { BUCKET: {} as any, SHARES: bucket as any, FIREBASE_PROJECT_NUMBER: "1", FIREBASE_APP_ID: "a" } satisfies Env, bucket };
}

const put = (body: Uint8Array, secret = SECRET, appCheck = "ok") =>
  new Request(`https://x/share/${ID}`, {
    method: "PUT", body,
    headers: { "X-Share-Write": secret, ...(appCheck ? { "X-Firebase-AppCheck": appCheck } : {}) },
  });
const del = (secret = SECRET) =>
  new Request(`https://x/share/${ID}`, { method: "DELETE", headers: { "X-Share-Write": secret } });
const get = (headers: Record<string, string> = {}) => new Request(`https://x/share/${ID}`, { headers });

describe("share links", () => {
  it("stores ciphertext and serves it back to anyone, with CORS", async () => {
    const { env, bucket } = envWith();
    expect((await handle(put(blob()), env, yes)).status).toBe(204);
    // The stored metadata is a hash, never the secret itself.
    expect(bucket.objects.get(`share/${ID}`)!.meta.wh).toMatch(/^[0-9a-f]{64}$/);
    expect(JSON.stringify(bucket.objects.get(`share/${ID}`)!.meta)).not.toContain(SECRET);
    const res = await handle(get(), env, no); // no App Check on read
    expect(res.status).toBe(200);
    expect(res.headers.get("access-control-allow-origin")).toBe("*");
    expect(res.headers.get("cache-control")).toBe("no-cache");
    expect(new Uint8Array(await res.arrayBuffer())).toEqual(blob());
  });

  it("answers 304 when the recipient already has the latest upload", async () => {
    const { env } = envWith();
    await handle(put(blob()), env, yes);
    const etag = (await handle(get(), env, no)).headers.get("etag")!;
    expect((await handle(get({ "if-none-match": etag }), env, no)).status).toBe(304);
  });

  it("lets the creator re-upload, and nobody else", async () => {
    const { env } = envWith();
    await handle(put(blob(64)), env, yes);
    expect((await handle(put(blob(80), OTHER), env, yes)).status).toBe(403);
    expect((await handle(put(blob(80)), env, yes)).status).toBe(204);
    expect((await (await handle(get(), env, no)).arrayBuffer()).byteLength).toBe(80);
  });

  it("requires App Check to upload", async () => {
    const { env } = envWith();
    expect((await handle(put(blob(), SECRET, ""), env, yes)).status).toBe(401);
    expect((await handle(put(blob()), env, no)).status).toBe(401);
  });

  it("revokes on DELETE without App Check, only for the creator, idempotently", async () => {
    const { env } = envWith();
    await handle(put(blob()), env, yes);
    expect((await handle(del(OTHER), env, no)).status).toBe(403);
    expect((await handle(del(), env, no)).status).toBe(204);
    expect((await handle(get(), env, no)).status).toBe(404);
    expect((await handle(del(), env, no)).status).toBe(204);
  });

  it("refuses oversized, too-short and wrong-version bodies", async () => {
    const { env } = envWith();
    expect((await handle(put(blob(MAX_SHARE_BYTES + 1)), env, yes)).status).toBe(413);
    expect((await handle(put(blob(10)), env, yes)).status).toBe(400);
    const v2 = blob(); v2[0] = 2;
    expect((await handle(put(v2), env, yes)).status).toBe(400);
  });

  it("refuses malformed ids and secrets", async () => {
    const { env } = envWith();
    const bad = new Request("https://x/share/..%2Fcatalog%2Fmanifest.json", { headers: {} });
    expect((await handle(bad, env, yes)).status).toBe(404);
    expect((await handle(put(blob(), "short"), env, yes)).status).toBe(401);
  });

  it("answers the CORS preflight", async () => {
    const { env } = envWith();
    const res = await handle(new Request(`https://x/share/${ID}`, { method: "OPTIONS" }), env, no);
    expect(res.status).toBe(204);
    expect(res.headers.get("access-control-allow-methods")).toContain("GET");
  });

  it("rate limits uploads, revokes and reads, with CORS on the 429", async () => {
    const { env } = envWith();
    const full = { limit: async () => ({ success: false }) } as any;
    const w = { ...env, SHARE_WRITE_IP_LIMITER: full };
    expect((await handle(put(blob()), w, yes)).status).toBe(429);
    expect((await handle(del(), w, yes)).status).toBe(429);
    const r = await handle(get(), { ...env, SHARE_READ_IP_LIMITER: full }, yes);
    expect(r.status).toBe(429);
    expect(r.headers.get("access-control-allow-origin")).toBe("*");
  });

  it("hides a list past its TTL even before R2's lifecycle deletes it", async () => {
    const { env, bucket } = envWith();
    expect((await handle(put(blob()), env, yes)).status).toBe(204);
    expect((await handle(get(), env, yes)).status).toBe(200);
    bucket.objects.get(`share/${ID}`)!.uploaded = new Date(Date.now() - 91 * 24 * 60 * 60 * 1000);
    expect((await handle(get(), env, yes)).status).toBe(404);
  });

  it("does not open catalog paths to writes", async () => {
    const { env } = envWith();
    const req = new Request("https://x/catalog/manifest.json", { method: "PUT", headers: { "X-Firebase-AppCheck": "ok" } });
    expect((await handle(req, env, yes)).status).toBe(405);
  });
});

describe("published copy records (/copy/<id>)", () => {
  const putCopy = (body: Uint8Array, secret = SECRET) =>
    new Request(`https://x/copy/${ID}`, { method: "PUT", body, headers: { "X-Share-Write": secret, "X-Firebase-AppCheck": "ok" } });
  const getCopy = () => new Request(`https://x/copy/${ID}`);

  it("stores under copy/, never under share/, and serves it to anyone", async () => {
    const { env, bucket } = envWith();
    expect((await handle(putCopy(blob()), env, yes)).status).toBe(204);
    expect(bucket.objects.has(`copy/${ID}`)).toBe(true);
    expect(bucket.objects.has(`share/${ID}`)).toBe(false);
    expect((await handle(getCopy(), env, no)).status).toBe(200);
    expect((await handle(get(), env, no)).status).toBe(404); // a copy id is not a share
  });

  it("outlives the 90-day share expiry, but not 400 days", async () => {
    const { env, bucket } = envWith();
    await handle(putCopy(blob()), env, yes);
    const day = 24 * 60 * 60 * 1000;
    bucket.objects.get(`copy/${ID}`)!.uploaded = new Date(Date.now() - 200 * day);
    expect((await handle(getCopy(), env, no)).status).toBe(200);
    bucket.objects.get(`copy/${ID}`)!.uploaded = new Date(Date.now() - 401 * day);
    expect((await handle(getCopy(), env, no)).status).toBe(404);
  });

  it("unpublishing needs the write secret and works without App Check", async () => {
    const { env, bucket } = envWith();
    await handle(putCopy(blob()), env, yes);
    const delCopy = (s: string) => new Request(`https://x/copy/${ID}`, { method: "DELETE", headers: { "X-Share-Write": s } });
    expect((await handle(delCopy(OTHER), env, no)).status).toBe(403);
    expect((await handle(delCopy(SECRET), env, no)).status).toBe(204);
    expect(bucket.objects.has(`copy/${ID}`)).toBe(false);
    // The label's scan goes straight back to the ordinary card page.
    expect((await handle(getCopy(), env, no)).status).toBe(404);
  });
});
