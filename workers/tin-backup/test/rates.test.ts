import { describe, it, expect, beforeEach } from "vitest";
import { handle, type Env } from "../src/index";
import { parseEcb, resetRatesMemo, FRESH_MS, ECB_URL, SOURCE, type RatesDeps } from "../src/rates";

const env = { BUCKET: {} as any, SHARES: {} as any, FIREBASE_PROJECT_NUMBER: "1", FIREBASE_APP_ID: "app" } as Env;
const yes = async () => true;
const no = async () => false;
const DAY = Date.parse("2026-12-24T15:00:00Z");

const xml = (rate = "1.0412", date = "2026-12-24") => `<?xml version="1.0" encoding="UTF-8"?>
<gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
  <gesmes:subject>Reference rates</gesmes:subject>
  <Cube><Cube time='${date}'>
    <Cube currency='JPY' rate='163.42'/>
    <Cube currency='USD' rate='${rate}'/>
    <Cube currency='GBP' rate='0.8301'/>
  </Cube></Cube>
</gesmes:Envelope>`;

function memoryCache() {
  const store = new Map<string, string>();
  return {
    store,
    match: async (k: RequestInfo | URL) => (store.has(String(k)) ? new Response(store.get(String(k))) : undefined),
    put: async (k: RequestInfo | URL, r: Response) => { store.set(String(k), await r.text()); },
  } as any;
}

function deps(body: () => Promise<Response>, cache = memoryCache(), now = () => DAY) {
  const calls: { url: string; init?: RequestInit }[] = [];
  const d: RatesDeps = {
    fetchFn: (async (url: any, init?: RequestInit) => { calls.push({ url: String(url), init }); return body(); }) as any,
    cache, now,
  };
  return { d, calls, cache };
}

const get = (headers: Record<string, string> = { "X-Firebase-AppCheck": "ok" }) =>
  new Request("https://x/rates?forward=me", { headers: { ...headers, "X-Forwarded-For": "203.0.113.9", cookie: "a=b" } });

beforeEach(() => resetRatesMemo());

describe("parseEcb", () => {
  it("reads the USD rate and the date", () => {
    expect(parseEcb(xml(), DAY)).toEqual({ usdPerEur: 1.0412, date: "2026-12-24" });
  });
  it("refuses an insane rate, a missing USD line, a fake date and a future date", () => {
    expect(parseEcb(xml("163.42"), DAY)).toBeNull();
    expect(parseEcb(xml("0"), DAY)).toBeNull();
    expect(parseEcb(xml().replace(/<Cube currency='USD'[^>]*>/, ""), DAY)).toBeNull();
    expect(parseEcb(xml("1.04", "2026-02-31"), DAY)).toBeNull();
    expect(parseEcb(xml("1.04", "2027-01-05"), DAY)).toBeNull();
    expect(parseEcb("<html>maintenance</html>", DAY)).toBeNull();
  });
});

describe("GET /rates", () => {
  it("needs App Check", async () => {
    const { d } = deps(async () => new Response(xml()));
    expect((await handle(get({}), env, yes, () => d)).status).toBe(401);
    expect((await handle(get(), env, no, () => d)).status).toBe(401);
  });

  it("405s anything but GET", async () => {
    const { d } = deps(async () => new Response(xml()));
    const req = new Request("https://x/rates", { method: "POST", headers: { "X-Firebase-AppCheck": "ok" } });
    expect((await handle(req, env, yes, () => d)).status).toBe(405);
  });

  it("returns USD per EUR with its date and the ECB credit, passing nothing on", async () => {
    const { d, calls } = deps(async () => new Response(xml()));
    const res = await handle(get(), env, yes, () => d);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ usdPerEur: 1.0412, date: "2026-12-24", source: SOURCE, stale: false });
    expect(calls).toHaveLength(1);
    expect(calls[0].url).toBe(ECB_URL);
    const sent = new Headers(calls[0].init?.headers);
    expect([...sent.keys()]).toEqual(["accept"]);
    expect(calls[0].init?.body).toBeUndefined();
  });

  it("asks the bank once per few hours", async () => {
    let now = DAY;
    const { d, calls } = deps(async () => new Response(xml()), memoryCache(), () => now);
    await handle(get(), env, yes, () => d);
    now += FRESH_MS - 1000;
    await handle(get(), env, yes, () => d);
    expect(calls).toHaveLength(1);
    now += 2000;
    await handle(get(), env, yes, () => d);
    expect(calls).toHaveLength(2);
  });

  it("uses the stored answer from another isolate while it is fresh", async () => {
    const cache = memoryCache();
    const first = deps(async () => new Response(xml()), cache);
    await handle(get(), env, yes, () => first.d);
    resetRatesMemo();
    const second = deps(async () => new Response("unreachable", { status: 500 }), cache);
    const res = await handle(get(), env, yes, () => second.d);
    expect((await res.json() as any).stale).toBe(false);
    expect(second.calls).toHaveLength(0);
  });

  it("serves the last good rate, marked stale, when the bank is down or insane", async () => {
    let now = DAY;
    const cache = memoryCache();
    const ok = deps(async () => new Response(xml()), cache, () => now);
    await handle(get(), env, yes, () => ok.d);
    now += FRESH_MS + 1;
    for (const bad of [async () => new Response("", { status: 503 }),
                       async () => new Response(xml("16.3")),
                       async () => { throw new Error("network"); }]) {
      resetRatesMemo();
      const down = deps(bad, cache, () => now);
      const res = await handle(get(), env, yes, () => down.d);
      expect(res.status).toBe(200);
      expect(await res.json()).toEqual({ usdPerEur: 1.0412, date: "2026-12-24", source: SOURCE, stale: true });
    }
  });

  it("503s with nothing to fall back on", async () => {
    const { d } = deps(async () => new Response("", { status: 500 }));
    const res = await handle(get(), env, yes, () => d);
    expect(res.status).toBe(503);
  });
});

describe("fromBank logging", () => {
  it("logs why the bank failed, with nothing from the phone's request", async () => {
    const logged: string[] = [];
    const orig = console.error;
    console.error = (...a: unknown[]) => { logged.push(a.map(String).join(" ")); };
    try {
      for (const bad of [async () => { throw new TypeError("Illegal invocation"); },
                         async () => new Response("", { status: 502 })]) {
        resetRatesMemo();
        const { d } = deps(bad);
        expect((await handle(get(), env, yes, () => d)).status).toBe(503);
      }
    } finally { console.error = orig; }
    expect(logged.some((l) => l.includes("TypeError: Illegal invocation"))).toBe(true);
    expect(logged.some((l) => l.includes("502"))).toBe(true);
    for (const l of logged) expect(l).not.toMatch(/203\.0\.113\.9|a=b|forward=me|"ok"/);
  });
});
