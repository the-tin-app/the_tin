import { describe, it, expect } from "vitest";
import { readFileSync } from "node:fs";
import {
  SHARE_MAX_BYTES, SHARE_TTL_DAYS, guardUpload, guardDelete, guardRead, readCapped, isExpired, expiresAt,
} from "../src/shareLimits";

const ID = "AbCdEfGhIjKlMnOpQrSt_-"; // 22 chars
const yes = async () => true;
const no = async () => false;

/// A limiter that allows `n` calls per key, like the real binding within one period.
function limiter(n: number) {
  const seen = new Map<string, number>();
  return {
    limit: async ({ key }: { key: string }) => {
      const c = (seen.get(key) ?? 0) + 1;
      seen.set(key, c);
      return { success: c <= n };
    },
  } as any;
}

function put(body: BodyInit | null, headers: Record<string, string> = {}, id = ID) {
  return new Request(`https://x/share/${id}`, {
    method: "PUT", body, headers: { "X-Firebase-AppCheck": "ok", "CF-Connecting-IP": "1.2.3.4", ...headers },
  });
}

function streamOf(total: number, chunk = 16 * 1024): ReadableStream<Uint8Array> {
  let sent = 0;
  return new ReadableStream({
    pull(c) {
      if (sent >= total) return c.close();
      const n = Math.min(chunk, total - sent);
      sent += n;
      c.enqueue(new Uint8Array(n));
    },
  });
}

describe("readCapped", () => {
  it("returns the bytes of a body under the cap", async () => {
    const out = await readCapped(put(new Uint8Array([1, 2, 3])));
    expect(out).toBeInstanceOf(Uint8Array);
    expect(Array.from(out as Uint8Array)).toEqual([1, 2, 3]);
  });

  it("accepts exactly the cap", async () => {
    const out = await readCapped(put(new Uint8Array(SHARE_MAX_BYTES)));
    expect((out as Uint8Array).byteLength).toBe(SHARE_MAX_BYTES);
  });

  it("413s on a declared Content-Length over the cap without reading", async () => {
    const req = new Request("https://x/share/a", {
      method: "PUT", body: streamOf(10), headers: { "content-length": String(SHARE_MAX_BYTES + 1) },
      duplex: "half",
    } as any);
    expect(((await readCapped(req)) as Response).status).toBe(413);
  });

  it("413s a streamed body that runs past the cap with no Content-Length", async () => {
    const req = new Request("https://x/share/a", { method: "PUT", body: streamOf(SHARE_MAX_BYTES + 1), duplex: "half" } as any);
    expect(req.headers.get("content-length")).toBeNull();
    expect(((await readCapped(req)) as Response).status).toBe(413);
  });

  it("400s an empty body", async () => {
    expect(((await readCapped(put(new Uint8Array(0)))) as Response).status).toBe(400);
    expect(((await readCapped(put(null))) as Response).status).toBe(400);
  });
});

describe("guardUpload", () => {
  it("passes a good upload through and returns its bytes", async () => {
    const out = await guardUpload(put(new Uint8Array([9])), {}, ID, yes);
    expect(out).toBeInstanceOf(Uint8Array);
  });

  it("404s an id that is not 22 base64url chars", async () => {
    for (const bad of ["short", ID + "x", "AbCdEfGhIjKlMnOpQrSt/.", "AbCdEfGhIjKlMnOpQrSt%2"]) {
      expect(((await guardUpload(put(new Uint8Array([1])), {}, bad, yes)) as Response).status).toBe(404);
    }
  });

  it("401s without an App Check token, or with one that fails", async () => {
    const noHeader = new Request(`https://x/share/${ID}`, { method: "PUT", body: "x" });
    expect(((await guardUpload(noHeader, {}, ID, yes)) as Response).status).toBe(401);
    expect(((await guardUpload(put("x"), {}, ID, no)) as Response).status).toBe(401);
  });

  it("rate-limits per share id before verifying App Check", async () => {
    let verified = 0;
    const verify = async () => { verified++; return true; };
    const env = { SHARE_WRITE_ID_LIMITER: limiter(6) };
    for (let i = 0; i < 6; i++) expect(await guardUpload(put("x"), env, ID, verify)).toBeInstanceOf(Uint8Array);
    const res = (await guardUpload(put("x"), env, ID, verify)) as Response;
    expect(res.status).toBe(429);
    expect(res.headers.get("retry-after")).toBe("60");
    expect(verified).toBe(6);
    // A different list is unaffected.
    expect(await guardUpload(put("x", {}, "B".repeat(22)), env, "B".repeat(22), verify)).toBeInstanceOf(Uint8Array);
  });

  it("rate-limits per client IP across ids", async () => {
    const env = { SHARE_WRITE_IP_LIMITER: limiter(2) };
    const ids = ["A", "B", "C"].map((c) => c.repeat(22));
    expect(await guardUpload(put("x", {}, ids[0]), env, ids[0], yes)).toBeInstanceOf(Uint8Array);
    expect(await guardUpload(put("x", {}, ids[1]), env, ids[1], yes)).toBeInstanceOf(Uint8Array);
    expect(((await guardUpload(put("x", {}, ids[2]), env, ids[2], yes)) as Response).status).toBe(429);
    const other = put("x", { "CF-Connecting-IP": "5.6.7.8" }, ids[2]);
    expect(await guardUpload(other, env, ids[2], yes)).toBeInstanceOf(Uint8Array);
  });

  it("413s an oversized upload even with a good token", async () => {
    expect(((await guardUpload(put(new Uint8Array(SHARE_MAX_BYTES + 1)), {}, ID, yes)) as Response).status).toBe(413);
  });
});

describe("guardDelete / guardRead", () => {
  it("delete needs no App Check but counts against write limits", async () => {
    const del = (h: Record<string, string> = {}) =>
      new Request(`https://x/share/${ID}`, { method: "DELETE", headers: { "CF-Connecting-IP": "1.2.3.4", ...h } });
    expect(await guardDelete(del(), {}, ID)).toBeNull();
    expect((await guardDelete(del(), {}, "nope"))!.status).toBe(404);
    const env = { SHARE_WRITE_ID_LIMITER: limiter(0) };
    expect((await guardDelete(del(), env, ID))!.status).toBe(429);
  });

  it("read needs no token but is rate-limited per IP", async () => {
    const get = () => new Request(`https://x/share/${ID}`, { headers: { "CF-Connecting-IP": "1.2.3.4" } });
    const env = { SHARE_READ_IP_LIMITER: limiter(1) };
    expect(await guardRead(get(), env, ID)).toBeNull();
    expect((await guardRead(get(), env, ID))!.status).toBe(429);
    expect((await guardRead(get(), {}, "nope"))!.status).toBe(404);
  });
});

describe("expiry", () => {
  const day = 24 * 60 * 60 * 1000;
  it("keeps an object inside the TTL and hides one past it", () => {
    const now = Date.UTC(2026, 11, 7);
    expect(isExpired(new Date(now - (SHARE_TTL_DAYS - 1) * day), now)).toBe(false);
    expect(isExpired(new Date(now - SHARE_TTL_DAYS * day), now)).toBe(false);
    expect(isExpired(new Date(now - SHARE_TTL_DAYS * day - 1), now)).toBe(true);
  });

  it("expiresAt is upload time plus the TTL", () => {
    const up = new Date(Date.UTC(2026, 0, 1));
    expect(expiresAt(up).getTime() - up.getTime()).toBe(SHARE_TTL_DAYS * day);
  });
});

describe("wrangler.jsonc", () => {
  // Missing bindings fail open by design, so pin that they are actually declared.
  it("declares every limiter shareLimits.ts reads, with a legal period", () => {
    const raw = readFileSync(new URL("../wrangler.jsonc", import.meta.url), "utf8").replace(/^\s*\/\/.*$/gm, "");
    const cfg = JSON.parse(raw);
    const names = (cfg.ratelimits ?? []).map((r: any) => r.name).sort();
    expect(names).toEqual([
      "PUSH_REGISTER_IP_LIMITER",
      "SHARE_READ_IP_LIMITER", "SHARE_WRITE_ID_LIMITER", "SHARE_WRITE_IP_LIMITER",
      "SYNC_READ_SPACE_LIMITER", "SYNC_WRITE_IP_LIMITER", "SYNC_WRITE_SPACE_LIMITER",
    ]);
    for (const r of cfg.ratelimits) expect([10, 60]).toContain(r.simple.period);
    expect(new Set(cfg.ratelimits.map((r: any) => r.namespace_id)).size).toBe(cfg.ratelimits.length);
  });

  it("README's lifecycle command matches SHARE_TTL_DAYS", () => {
    const readme = readFileSync(new URL("../README.md", import.meta.url), "utf8");
    expect(readme).toContain(`--expire-days ${SHARE_TTL_DAYS}`);
  });
});
