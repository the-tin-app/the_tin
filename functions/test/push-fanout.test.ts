import { describe, it, expect } from "vitest";
import { fanout, type FanoutFetch } from "../scripts/push-fanout";

const page = (p: object, ok = true, status = 200) => ({ ok, status, json: async () => p });

describe("fanout", () => {
  it("walks the cursor to the end, summing pages, with the bearer secret and version", async () => {
    const seen: { auth: string; body: any }[] = [];
    const pages = [
      { sent: 40, pruned: 1, retried: 0, next: "c1" },
      { sent: 40, pruned: 0, retried: 2, next: "c2" },
      { sent: 7, pruned: 0, retried: 0, next: null },
    ];
    const fetchFn: FanoutFetch = async (_u, init) => {
      seen.push({ auth: init.headers.authorization, body: JSON.parse(init.body) });
      return page(pages[seen.length - 1]);
    };
    const r = await fanout({ url: "https://x/push/fanout", secret: "s3", version: 9, fetchFn });
    expect(r).toEqual({ sent: 87, pruned: 1, retried: 2, skipped: 0, pages: 3, complete: true });
    expect(seen.map((s) => s.body)).toEqual([{ version: 9 }, { version: 9, cursor: "c1" }, { version: 9, cursor: "c2" }]);
    expect(seen.every((s) => s.auth === "Bearer s3")).toBe(true);
  });

  it("throws on a refused page, so the nightly can warn", async () => {
    const fetchFn: FanoutFetch = async () => page({}, false, 502);
    await expect(fanout({ url: "u", secret: "s", version: 1, fetchFn })).rejects.toThrow("HTTP 502");
  });

  it("stops at maxPages on a cursor that never ends, and says it is incomplete", async () => {
    const fetchFn: FanoutFetch = async () => page({ sent: 1, pruned: 0, retried: 0, next: "again" });
    const r = await fanout({ url: "u", secret: "s", version: 1, fetchFn, maxPages: 5 });
    expect(r.pages).toBe(5);
    expect(r.complete).toBe(false);
  });

  it("never logs the secret", async () => {
    const logs: string[] = [];
    await fanout({ url: "u", secret: "TOPSECRET", version: 1, log: (m) => logs.push(m),
      fetchFn: async () => page({ sent: 1, pruned: 0, retried: 0, next: null }) });
    expect(logs.join("\n")).not.toContain("TOPSECRET");
  });
});
