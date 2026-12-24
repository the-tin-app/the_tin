import { describe, it, expect } from "vitest";
import { handle, type Env } from "../src/index";
import {
  SYNC_SEGMENT_MAX_BYTES, SYNC_SNAPSHOT_MAX_BYTES, SYNC_SPACE_MAX_OBJECTS,
} from "../src/sync";

const yes = async () => true;
const no = async () => false;

/// In-memory stand-in for the R2 surface sync.ts uses: get, head, put, delete (one or many), list.
function fakeBucket() {
  const objects = new Map<string, { bytes: Uint8Array; meta: Record<string, string>; etag: string; uploaded: Date }>();
  let n = 0;
  const meta = (key: string, o: any) => ({
    key, size: o.bytes.byteLength, etag: o.etag, httpEtag: `"${o.etag}"`, uploaded: o.uploaded, customMetadata: o.meta,
  });
  return {
    objects,
    lists: 0,
    get: async (key: string) => {
      const o = objects.get(key);
      return o ? { ...meta(key, o), body: new Blob([o.bytes]).stream() } : null;
    },
    head: async (key: string) => { const o = objects.get(key); return o ? meta(key, o) : null; },
    put: async (key: string, bytes: Uint8Array, opts?: { customMetadata?: Record<string, string> }) => {
      objects.set(key, { bytes, meta: opts?.customMetadata ?? {}, etag: `e${++n}`, uploaded: new Date() });
    },
    delete: async (keys: string | string[]) => { for (const k of [keys].flat()) objects.delete(k); },
    async list({ prefix, cursor }: { prefix: string; cursor?: string }) {
      this.lists++;
      // Two-item pages, to exercise the paging loop.
      const all = [...objects.keys()].filter((k) => k.startsWith(prefix)).sort();
      const start = cursor ? Number(cursor) : 0;
      const page = all.slice(start, start + 2);
      const truncated = start + 2 < all.length;
      return { objects: page.map((k) => meta(k, objects.get(k)!)), truncated, cursor: truncated ? String(start + 2) : undefined };
    },
  };
}

const SPACE = "S".repeat(43);
const AUTH = "a".repeat(43);
const OTHER = "b".repeat(43);
const DEV = "D".repeat(22);
const seg = (seq: number, dev = DEV) => `seg/${dev}/${String(seq).padStart(10, "0")}`;
const blob = (n = 64) => { const b = new Uint8Array(n); b[0] = 1; return b; };

function envWith(bucket: any = fakeBucket()) {
  return { env: { BUCKET: {} as any, SHARES: {} as any, SYNC: bucket, FIREBASE_PROJECT_NUMBER: "1", FIREBASE_APP_ID: "a" } satisfies Env, bucket };
}

const url = (name?: string, space = SPACE) => `https://x/sync/${space}${name ? `/o/${name}` : ""}`;
const put = (name: string, body: Uint8Array, auth = AUTH, appCheck = "ok") =>
  new Request(url(name), { method: "PUT", body, headers: { "X-Sync-Auth": auth, ...(appCheck ? { "X-Firebase-AppCheck": appCheck } : {}) } });
const get = (name?: string, auth = AUTH) => new Request(url(name), { headers: { "X-Sync-Auth": auth } });
const del = (name?: string, auth = AUTH) => new Request(url(name), { method: "DELETE", headers: { "X-Sync-Auth": auth } });

describe("sync", () => {
  it("answers 503 until the bucket is bound", async () => {
    const { env } = envWith(null);
    const res = await handle(get(), env, yes);
    expect(res.status).toBe(503);
    expect(await res.json()).toEqual({ error: "sync_not_configured" });
  });

  it("stores segments and a snapshot, lists them, and serves them back", async () => {
    const { env, bucket } = envWith();
    expect((await handle(put(seg(1), blob(100)), env, yes)).status).toBe(204);
    expect((await handle(put(seg(2), blob(50)), env, yes)).status).toBe(204);
    expect((await handle(put(`snap/${DEV}`, blob(70)), env, yes)).status).toBe(204);
    // The owner marker holds a hash of the auth value, never the value.
    const owner = bucket.objects.get(`sync/${SPACE}/owner`)!;
    expect(owner.meta.wh).toMatch(/^[0-9a-f]{64}$/);
    expect(JSON.stringify(owner.meta)).not.toContain(AUTH);

    const list = await handle(get(), env, no);   // reads need no App Check
    expect(list.status).toBe(200);
    expect(list.headers.get("cache-control")).toBe("no-store");
    const { objects } = (await list.json()) as any;
    expect(objects.map((o: any) => o.name).sort()).toEqual([seg(1), seg(2), `snap/${DEV}`]);
    expect(objects.find((o: any) => o.name === seg(1)).size).toBe(100);

    const one = await handle(get(seg(2)), env, no);
    expect(one.status).toBe(200);
    expect(new Uint8Array(await one.arrayBuffer()).byteLength).toBe(50);
  });

  it("refuses a different auth value for an existing space, on every method", async () => {
    const { env } = envWith();
    await handle(put(seg(1), blob()), env, yes);
    expect((await handle(put(seg(2), blob(), OTHER), env, yes)).status).toBe(403);
    expect((await handle(get(undefined, OTHER), env, yes)).status).toBe(403);
    expect((await handle(get(seg(1), OTHER), env, yes)).status).toBe(403);
    expect((await handle(del(undefined, OTHER), env, yes)).status).toBe(403);
  });

  it("requires App Check to write, but not to read or delete", async () => {
    const { env, bucket } = envWith();
    expect((await handle(put(seg(1), blob(), AUTH, ""), env, yes)).status).toBe(401);
    expect((await handle(put(seg(1), blob()), env, no)).status).toBe(401);
    expect(bucket.objects.size).toBe(0);
    await handle(put(seg(1), blob()), env, yes);
    expect((await handle(del(seg(1)), env, no)).status).toBe(204);
    expect(bucket.objects.has(`sync/${SPACE}/o/${seg(1)}`)).toBe(false);
  });

  it("never lets a segment be overwritten; a snapshot may be", async () => {
    const { env, bucket } = envWith();
    await handle(put(seg(1), blob(40)), env, yes);
    expect((await handle(put(seg(1), blob(80)), env, yes)).status).toBe(409);
    expect(bucket.objects.get(`sync/${SPACE}/o/${seg(1)}`)!.bytes.byteLength).toBe(40);
    await handle(put(`snap/${DEV}`, blob(40)), env, yes);
    expect((await handle(put(`snap/${DEV}`, blob(80)), env, yes)).status).toBe(204);
    expect(bucket.objects.get(`sync/${SPACE}/o/snap/${DEV}`)!.bytes.byteLength).toBe(80);
  });

  it("rejects malformed names, spaces, auth and bodies", async () => {
    const { env } = envWith();
    for (const path of [
      `https://x/sync/short`, url("seg/x/1"), url(`snap/${DEV}/extra`), url(`seg/${DEV}/12`),
      `https://x/sync/${SPACE}/list`, url(`seg%2F..%2F..%2Fowner`),
    ]) {
      expect((await handle(new Request(path, { headers: { "X-Sync-Auth": AUTH } }), env, yes)).status).toBe(404);
    }
    expect((await handle(get(undefined, "short"), env, yes)).status).toBe(401);
    expect((await handle(new Request(url()), env, yes)).status).toBe(401);
    const bad = new Uint8Array(64); bad[0] = 2;
    expect((await handle(put(seg(1), bad), env, yes)).status).toBe(400);
    expect((await handle(put(seg(1), blob(10)), env, yes)).status).toBe(400);
    expect((await handle(new Request(url(), { method: "PUT", body: blob(), headers: { "X-Sync-Auth": AUTH, "X-Firebase-AppCheck": "ok" } }), env, yes)).status).toBe(405);
    expect((await handle(new Request(url(), { method: "POST", headers: { "X-Sync-Auth": AUTH } }), env, yes)).status).toBe(405);
  });

  it("caps segment and snapshot sizes separately", async () => {
    const { env } = envWith();
    expect((await handle(put(seg(1), blob(SYNC_SEGMENT_MAX_BYTES + 1)), env, yes)).status).toBe(413);
    expect((await handle(put(`snap/${DEV}`, blob(SYNC_SEGMENT_MAX_BYTES + 1)), env, yes)).status).toBe(204);
    expect((await handle(put(`snap/${DEV}`, blob(SYNC_SNAPSHOT_MAX_BYTES + 1)), env, yes)).status).toBe(413);
  });

  it("enforces the per-space object quota, counting a snapshot rewrite as no new object", async () => {
    const { env, bucket } = envWith();
    await handle(put(`snap/${DEV}`, blob()), env, yes);
    for (let i = 1; i < SYNC_SPACE_MAX_OBJECTS; i++) {
      bucket.objects.set(`sync/${SPACE}/o/${seg(i)}`, { bytes: blob(), meta: {}, etag: "x", uploaded: new Date() });
    }
    const res = await handle(put(seg(9999), blob()), env, yes);
    expect(res.status).toBe(507);
    expect(((await res.json()) as any).error).toBe("quota_exceeded");
    expect((await handle(put(`snap/${DEV}`, blob(90)), env, yes)).status).toBe(204);
  });

  it("deleting the space removes every object and the owner, and is idempotent", async () => {
    const { env, bucket } = envWith();
    for (let i = 1; i <= 5; i++) await handle(put(seg(i), blob()), env, yes);
    await handle(put(`snap/${DEV}`, blob()), env, yes);
    bucket.objects.set("sync/" + "T".repeat(43) + "/owner", { bytes: blob(), meta: {}, etag: "y", uploaded: new Date() });
    expect((await handle(del(), env, no)).status).toBe(204);
    expect([...bucket.objects.keys()]).toEqual(["sync/" + "T".repeat(43) + "/owner"]);   // other spaces untouched
    expect((await handle(del(), env, no)).status).toBe(204);
    expect((await handle(get(), env, no)).status).toBe(404);
    // A fresh space can be claimed again after a wipe, by anyone holding a key.
    expect((await handle(put(seg(1), blob(), OTHER), env, yes)).status).toBe(204);
  });

  it("rate-limits writes per IP and per space, and reads per space", async () => {
    const deny = { limit: async () => ({ success: false }) } as unknown as RateLimit;
    const { env } = envWith();
    const limited = (k: string) => ({ ...env, [k]: deny });
    expect((await handle(put(seg(1), blob()), limited("SYNC_WRITE_IP_LIMITER"), yes)).status).toBe(429);
    expect((await handle(del(), limited("SYNC_WRITE_SPACE_LIMITER"), yes)).status).toBe(429);
    expect((await handle(get(), limited("SYNC_READ_SPACE_LIMITER"), yes)).status).toBe(429);
    // A rate-limited write never reaches App Check.
    let verified = false;
    await handle(put(seg(1), blob()), limited("SYNC_WRITE_IP_LIMITER"), async () => (verified = true));
    expect(verified).toBe(false);
  });
});
