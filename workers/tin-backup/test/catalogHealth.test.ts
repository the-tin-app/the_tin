import { describe, it, expect } from "vitest";
import { handle } from "../src/index";
import { handleCatalogHealth, MAX_AGE_HOURS } from "../src/catalogHealth";

const now = Date.parse("2026-12-31T12:00:00Z");
const hours = (n: number) => new Date(now - n * 3_600_000);
const env = (uploaded: Date | null, extra = {}) =>
  ({ BUCKET: { head: async (k: string) => (k === "catalog/manifest.json" && uploaded ? { uploaded } : null) }, ...extra }) as any;
const get = (method = "GET") => new Request("https://x/health/catalog", { method });

describe("GET /health/catalog", () => {
  it("is 200 after a normal night", async () => {
    const res = await handleCatalogHealth(get(), env(hours(11)), now);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true, uploaded: hours(11).toISOString(), ageHours: 11 });
  });

  it("stays 200 at the limit and is 503 an hour past it", async () => {
    expect((await handleCatalogHealth(get(), env(hours(MAX_AGE_HOURS)), now)).status).toBe(200);
    const res = await handleCatalogHealth(get(), env(hours(MAX_AGE_HOURS + 1)), now);
    expect(res.status).toBe(503);
    expect(((await res.json()) as any).ok).toBe(false);
  });

  it("is 503 when the manifest is gone", async () => {
    expect((await handleCatalogHealth(get(), env(null), now)).status).toBe(503);
  });

  it("warns long before the 21-day expiry rule deletes the current catalog", () => {
    expect(MAX_AGE_HOURS).toBeLessThan(21 * 24 / 2);
  });

  it("405s a non-GET and 429s over the limit", async () => {
    expect((await handleCatalogHealth(get("PUT"), env(hours(1)), now)).status).toBe(405);
    const full = { SHARE_READ_IP_LIMITER: { limit: async () => ({ success: false }) } };
    expect((await handleCatalogHealth(get(), env(hours(1), full), now)).status).toBe(429);
  });

  it("is routed without App Check, and the catalog itself still needs it", async () => {
    const e = env(new Date());
    expect((await handle(get(), e, async () => false)).status).toBe(200);
    expect((await handle(new Request("https://x/catalog/manifest.json"), e, async () => false)).status).toBe(401);
  });
});
