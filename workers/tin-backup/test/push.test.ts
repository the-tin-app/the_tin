import { describe, it, expect, beforeEach } from "vitest";
import { handle, type Env } from "../src/index";
import { handlePush, DEFAULT_BATCH } from "../src/push";
import { makeProviderToken, sendSilentPush, resetProviderTokenCache } from "../src/apns";
import type { ApnsOutcome } from "../src/apns";

const yes = async () => true;
const no = async () => false;

/// In-memory KV: put/get/delete/list with prefix, limit and cursor, plus recorded TTLs.
function fakeKv() {
  const data = new Map<string, string>();
  const ttl = new Map<string, number | undefined>();
  return {
    data, ttl,
    get: async (k: string) => data.get(k) ?? null,
    put: async (k: string, v: string, o?: { expirationTtl?: number }) => { data.set(k, v); ttl.set(k, o?.expirationTtl); },
    delete: async (k: string) => { data.delete(k); },
    list: async ({ prefix = "", limit = 1000, cursor }: { prefix?: string; limit?: number; cursor?: string }) => {
      const all = [...data.keys()].filter((k) => k.startsWith(prefix)).sort();
      const start = cursor ? Number(cursor) : 0;
      const keys = all.slice(start, start + limit).map((name) => ({ name }));
      const end = start + limit;
      return end >= all.length ? { keys, list_complete: true as const } : { keys, list_complete: false as const, cursor: String(end) };
    },
  };
}

const TOK = "a".repeat(64);
const SECRET = "fanout-secret";
const mk = (kv = fakeKv(), extra: Partial<Env> = {}) =>
  ({ kv, env: { BUCKET: {} as any, SHARES: {} as any, FIREBASE_PROJECT_NUMBER: "1", FIREBASE_APP_ID: "a",
    PUSH_TOKENS: kv as any, PUSH_TRIGGER_SECRET: SECRET, ...extra } as Env });
const reg = (body: unknown, method = "PUT", appCheck: string | null = "ok") =>
  new Request("https://x/push/register", { method, body: JSON.stringify(body),
    headers: appCheck ? { "X-Firebase-AppCheck": appCheck } : {} });
const fan = (body: unknown, auth: string | null = `Bearer ${SECRET}`) =>
  new Request("https://x/push/fanout", { method: "POST", body: JSON.stringify(body), headers: auth ? { authorization: auth } : {} });

describe("registration", () => {
  it("stores a token under a hashed key, with an expiry", async () => {
    const { kv, env } = mk();
    const res = await handle(reg({ token: TOK.toUpperCase(), env: "sandbox" }), env, yes);
    expect(res.status).toBe(204);
    const [[key, value]] = [...kv.data];
    expect(key).toMatch(/^t\/[0-9a-f]{64}$/);
    expect(key).not.toContain(TOK);
    expect(JSON.parse(value)).toMatchObject({ token: TOK, env: "sandbox" });
    expect(kv.ttl.get(key)).toBe(180 * 24 * 3600);
  });

  it("is idempotent: the same token twice is one entry", async () => {
    const { kv, env } = mk();
    await handle(reg({ token: TOK, env: "production" }), env, yes);
    await handle(reg({ token: TOK, env: "production" }), env, yes);
    expect(kv.data.size).toBe(1);
  });

  it("needs App Check to register", async () => {
    const { kv, env } = mk();
    expect((await handle(reg({ token: TOK, env: "production" }, "PUT", null), env, yes)).status).toBe(401);
    expect((await handle(reg({ token: TOK, env: "production" }), env, no)).status).toBe(401);
    expect(kv.data.size).toBe(0);
  });

  it("rejects a malformed token, an unknown environment, junk and oversize bodies", async () => {
    const { env } = mk();
    expect((await handle(reg({ token: "xyz", env: "production" }), env, yes)).status).toBe(400);
    expect((await handle(reg({ token: TOK, env: "staging" }), env, yes)).status).toBe(400);
    expect((await handle(reg({ token: TOK }), env, yes)).status).toBe(400);
    expect((await handle(new Request("https://x/push/register", { method: "PUT", body: "nope", headers: { "X-Firebase-AppCheck": "ok" } }), env, yes)).status).toBe(400);
    expect((await handle(reg({ token: TOK, env: "production", pad: "x".repeat(2000) }), env, yes)).status).toBe(400);
  });

  it("opting out needs no App Check and is idempotent", async () => {
    const { kv, env } = mk();
    await handle(reg({ token: TOK, env: "production" }), env, yes);
    expect(kv.data.size).toBe(1);
    expect((await handle(reg({ token: TOK }, "DELETE", null), env, no)).status).toBe(204);
    expect(kv.data.size).toBe(0);
    expect((await handle(reg({ token: TOK }, "DELETE", null), env, no)).status).toBe(204);
  });

  it("rate-limits registrations per IP", async () => {
    const { env } = mk(undefined, { PUSH_REGISTER_IP_LIMITER: { limit: async () => ({ success: false }) } as any });
    const res = await handle(reg({ token: TOK, env: "production" }), env, yes);
    expect(res.status).toBe(429);
    expect(res.headers.get("retry-after")).toBe("60");
  });

  it("answers 503, not 500, when the KV namespace is not bound yet", async () => {
    const { env } = mk();
    delete (env as any).PUSH_TOKENS;
    const res = await handle(reg({ token: TOK, env: "production" }), env, yes);
    expect(res.status).toBe(503);
    expect(await res.json()).toEqual({ error: "push_not_configured" });
  });

  it("leaves the other routes alone", async () => {
    const { env } = mk();
    expect((await handle(new Request("https://x/push/other"), env, yes)).status).toBe(404);
    expect((await handle(new Request("https://x/push/register"), env, yes)).status).toBe(405);
  });
});

describe("fanout", () => {
  const seed = async (kv: ReturnType<typeof fakeKv>, n: number) => {
    for (let i = 0; i < n; i++) {
      const token = i.toString(16).padStart(64, "0");
      kv.data.set(`t/k${String(i).padStart(3, "0")}`, JSON.stringify({ token, env: i % 2 ? "sandbox" : "production", at: "x" }));
    }
  };
  const run = (env: Env, req: Request, send: (e: Env, t: string, h: any, v: number) => Promise<ApnsOutcome>) =>
    handlePush(req, env, yes, send);

  it("refuses without the right bearer secret, and when no secret is configured", async () => {
    const { env } = mk();
    const send = async () => "ok" as ApnsOutcome;
    expect((await run(env, fan({ version: 5 }, null), send)).status).toBe(401);
    expect((await run(env, fan({ version: 5 }, "Bearer wrong"), send)).status).toBe(401);
    expect((await run(env, fan({ version: 5 }, SECRET), send)).status).toBe(401);
    const open = mk(undefined, { PUSH_TRIGGER_SECRET: undefined }).env;
    expect((await run(open, fan({ version: 5 }, "Bearer "), send)).status).toBe(401);
  });

  it("validates the catalog version", async () => {
    const { env } = mk();
    const send = async () => "ok" as ApnsOutcome;
    for (const v of [0, -1, 1.5, "7", null]) expect((await run(env, fan({ version: v }), send)).status).toBe(400);
  });

  it("sends each token the host it registered with and the catalog version", async () => {
    const { kv, env } = mk();
    await seed(kv, 3);
    const calls: [string, string, number][] = [];
    const res = await run(env, fan({ version: 42 }), async (_e, t, h, v) => { calls.push([t, h, v]); return "ok"; });
    expect(await res.json()).toEqual({ sent: 3, pruned: 0, retried: 0, skipped: 0, next: null });
    expect(calls.map((c) => c[1])).toEqual(["production", "sandbox", "production"]);
    expect(calls.every((c) => c[2] === 42)).toBe(true);
  });

  it("pages: bounded per call, cursor walks the whole set exactly once", async () => {
    const { kv, env } = mk(undefined, { PUSH_BATCH: "2" });
    await seed(kv, 5);
    const seen: string[] = [];
    const send = async (_e: Env, t: string) => { seen.push(t); return "ok" as ApnsOutcome; };
    let cursor: string | null | undefined; let pages = 0;
    do {
      const res = await run(env, fan({ version: 1, cursor }), send);
      cursor = ((await res.json()) as any).next; pages++;
    } while (cursor);
    expect(pages).toBe(3);
    expect(new Set(seen).size).toBe(5);
    expect(seen.length).toBe(5);
  });

  it("clamps the batch size, defaulting when PUSH_BATCH is junk", async () => {
    const { kv, env } = mk(undefined, { PUSH_BATCH: "banana" });
    await seed(kv, DEFAULT_BATCH + 3);
    const res = await run(env, fan({ version: 1 }), async () => "ok");
    const body = (await res.json()) as any;
    expect(body.sent).toBe(DEFAULT_BATCH);
    expect(body.next).not.toBeNull();
  });

  it("prunes dead tokens, keeps retried ones", async () => {
    const { kv, env } = mk();
    await seed(kv, 3);
    const outcomes: ApnsOutcome[] = ["ok", "gone", "retry"];
    let i = 0;
    const res = await run(env, fan({ version: 1 }), async () => outcomes[i++]);
    expect(await res.json()).toEqual({ sent: 1, pruned: 1, retried: 1, skipped: 0, next: null });
    expect([...kv.data.keys()]).toEqual(["t/k000", "t/k002"]);
  });

  it("drops a corrupt entry instead of failing the run", async () => {
    const { kv, env } = mk();
    kv.data.set("t/bad", "{not json");
    const res = await run(env, fan({ version: 1 }), async () => "ok");
    expect(((await res.json()) as any).pruned).toBe(1);
    expect(kv.data.size).toBe(0);
  });

  it("502s and deletes NOTHING when APNs rejects our credentials for production", async () => {
    const { kv, env } = mk();
    await seed(kv, 3);   // tokens 0 and 2 are production, 1 is sandbox
    const res = await run(env, fan({ version: 1 }), async (_e, t) => (t.endsWith("2") ? "auth" : "gone"));
    expect(res.status).toBe(502);
    expect(kv.data.size).toBe(3);
  });

  it("a Production-only key refused for a sandbox (Xcode) token skips it and carries on", async () => {
    const { kv, env } = mk();
    await seed(kv, 4);   // 0, 2 production; 1, 3 sandbox
    const outcomes: Record<string, ApnsOutcome> = { production: "ok", sandbox: "auth" };
    const res = await run(env, fan({ version: 1 }), async (_e, _t, h) => outcomes[h]);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ sent: 2, pruned: 0, retried: 0, skipped: 2, next: null });
    expect(kv.data.size).toBe(4);   // the sandbox tokens are kept, not pruned
  });

  it("treats a thrown send (e.g. APNs key not configured) as an auth failure, not a prune", async () => {
    const { kv, env } = mk();
    await seed(kv, 1);
    const res = await run(env, fan({ version: 1 }), async () => { throw new Error("apns_not_configured"); });
    expect(res.status).toBe(502);
    expect(kv.data.size).toBe(1);
  });

  it("an empty registry is a clean no-op", async () => {
    const { env } = mk();
    const res = await run(env, fan({ version: 1 }), async () => "ok");
    expect(await res.json()).toEqual({ sent: 0, pruned: 0, retried: 0, skipped: 0, next: null });
  });
});

describe("APNs client", () => {
  async function testKey() {
    const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
    const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
    let bin = ""; for (const b of der) bin += String.fromCharCode(b);
    const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(bin).replace(/(.{64})/g, "$1\n")}\n-----END PRIVATE KEY-----`;
    return { pem, pub: pair.publicKey };
  }
  const apns = async () => ({ APNS_KEY_P8: (await testKey()).pem, APNS_KEY_ID: "ABC123DEFG", APNS_TEAM_ID: "TEAM123456" });
  beforeEach(() => resetProviderTokenCache());

  it("mints an ES256 JWT APNs can verify: kid, iss, iat, raw r||s signature", async () => {
    const { pem, pub } = await testKey();
    const jwt = await makeProviderToken({ APNS_KEY_P8: pem, APNS_KEY_ID: "ABC123DEFG", APNS_TEAM_ID: "TEAM123456" }, 1_700_000_000);
    const [h, p, s] = jwt.split(".");
    const dec = (x: string) => JSON.parse(atob(x.replaceAll("-", "+").replaceAll("_", "/")));
    expect(dec(h)).toEqual({ alg: "ES256", kid: "ABC123DEFG" });
    expect(dec(p)).toEqual({ iss: "TEAM123456", iat: 1_700_000_000 });
    const sig = Uint8Array.from(atob(s.replaceAll("-", "+").replaceAll("_", "/")), (c) => c.charCodeAt(0));
    expect(sig.length).toBe(64);
    expect(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pub, sig, new TextEncoder().encode(`${h}.${p}`))).toBe(true);
  });

  it("refuses to mint without credentials", async () => {
    await expect(makeProviderToken({}, 1)).rejects.toThrow("apns_not_configured");
  });

  it("posts a content-free background push to the right host", async () => {
    const env = await apns();
    let seen: { url: string; init: RequestInit } | null = null;
    const f = (async (url: string, init: RequestInit) => { seen = { url, init }; return new Response(null, { status: 200 }); }) as any;
    expect(await sendSilentPush(env, "ab".repeat(32), "sandbox", 77, f)).toBe("ok");
    expect(seen!.url).toBe(`https://api.sandbox.push.apple.com/3/device/${"ab".repeat(32)}`);
    const h = seen!.init.headers as Record<string, string>;
    expect(h["apns-push-type"]).toBe("background");
    expect(h["apns-priority"]).toBe("5");
    expect(h["apns-topic"]).toBe("ai.reyes.thetin");
    expect(h.authorization).toMatch(/^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
    expect(JSON.parse(seen!.init.body as string)).toEqual({ aps: { "content-available": 1 }, v: 77 });
    await sendSilentPush(env, "ab".repeat(32), "production", 77, f);
    expect(seen!.url.startsWith("https://api.push.apple.com/")).toBe(true);
  });

  it("maps APNs answers to outcomes", async () => {
    const env = await apns();
    const answer = (status: number, reason?: string) =>
      (async () => new Response(reason ? JSON.stringify({ reason }) : null, { status })) as any;
    const t = "ab".repeat(32);
    expect(await sendSilentPush(env, t, "production", 1, answer(410, "Unregistered"))).toBe("gone");
    expect(await sendSilentPush(env, t, "production", 1, answer(400, "BadDeviceToken"))).toBe("gone");
    expect(await sendSilentPush(env, t, "production", 1, answer(400, "DeviceTokenNotForTopic"))).toBe("gone");
    expect(await sendSilentPush(env, t, "production", 1, answer(403, "InvalidProviderToken"))).toBe("auth");
    expect(await sendSilentPush(env, t, "production", 1, answer(400, "MissingTopic"))).toBe("auth");
    expect(await sendSilentPush(env, t, "production", 1, answer(429, "TooManyRequests"))).toBe("retry");
    expect(await sendSilentPush(env, t, "production", 1, answer(503))).toBe("retry");
    expect(await sendSilentPush(env, t, "production", 1, (async () => { throw new Error("net"); }) as any)).toBe("retry");
  });

  it("reuses the provider token within its window (APNs rate-limits minting)", async () => {
    const env = await apns();
    const auths: string[] = [];
    const f = (async (_u: string, init: RequestInit) => { auths.push((init.headers as any).authorization); return new Response(null, { status: 200 }); }) as any;
    await sendSilentPush(env, "ab".repeat(32), "production", 1, f);
    await sendSilentPush(env, "cd".repeat(32), "production", 1, f);
    expect(auths[0]).toBe(auths[1]);
  });
});

describe("wrangler.jsonc (push)", () => {
  it("never ships a placeholder KV id: the binding is absent until the namespace exists", async () => {
    const { readFileSync } = await import("node:fs");
    const raw = readFileSync(new URL("../wrangler.jsonc", import.meta.url), "utf8").replace(/^\s*\/\/.*$/gm, "");
    const cfg = JSON.parse(raw);
    for (const ns of cfg.kv_namespaces ?? []) expect(ns.id).not.toMatch(/[<>]/);
  });
});
