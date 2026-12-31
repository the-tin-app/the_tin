import { describe, it, expect, beforeEach, afterEach, vi } from "vitest";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { loadEurPrices } from "../src/pipeline/cardmarket";

const guide = (createdAt: string, prices: Record<number, number | null>, version = 1) => ({
  version, createdAt, priceGuides: Object.entries(prices).map(([id, trend]) => ({ idProduct: Number(id), trend })),
});
const down = async () => { throw new Error("503"); };

describe("loadEurPrices", () => {
  let dir: string, file: string;
  beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "eur-")); file = join(dir, "feeds", "guide.json"); vi.spyOn(console, "warn").mockImplementation(() => {}); });
  afterEach(() => { rmSync(dir, { recursive: true, force: true }); vi.restoreAllMocks(); });
  const save = async (g: unknown) => { await loadEurPrices(file, async () => g); };

  it("downloads again even when a saved copy exists (euro prices froze on the first one)", async () => {
    await save(guide("2026-08-01", { 1: 5, 2: 7 }));
    const r = await loadEurPrices(file, async () => guide("2026-12-30", { 1: 6, 2: 7.5, 3: 0, 4: null }));
    expect([...r.eur]).toEqual([[1, 6], [2, 7.5]]);
    expect(r).toMatchObject({ createdAt: "2026-12-30", fresh: true });
    expect(JSON.parse(readFileSync(file, "utf8")).createdAt).toBe("2026-12-30");
    expect(readdirSync(join(dir, "feeds"))).toEqual(["guide.json"]);
  });

  it("falls back to the saved copy when the download fails, changes shape, or comes back cut short", async () => {
    await save(guide("2026-12-29", { 1: 5, 2: 7, 3: 9 }));
    for (const bad of [down, async () => guide("2026-12-30", { 1: 6, 2: 8, 3: 9 }, 2), async () => guide("2026-12-30", { 1: 6 }), async () => ({ version: 1 })]) {
      const r = await loadEurPrices(file, bad);
      expect(r).toMatchObject({ createdAt: "2026-12-29", fresh: false });
      expect(r.eur.get(1)).toBe(5);
      expect(JSON.parse(readFileSync(file, "utf8")).createdAt).toBe("2026-12-29");
    }
    expect(console.warn).toHaveBeenCalledTimes(4);
  });

  it("a damaged saved copy doesn't block a good download", async () => {
    await save(guide("2026-12-29", { 1: 5 }));
    writeFileSync(file, "{ cut");
    expect((await loadEurPrices(file, async () => guide("2026-12-30", { 1: 6 }))).eur.get(1)).toBe(6);
  });

  it("with nothing saved and nothing to download, the build stops as before", async () => {
    await expect(loadEurPrices(file, down)).rejects.toThrow("503");
    expect(existsSync(file)).toBe(false);
  });
});
