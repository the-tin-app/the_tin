// The Worker's real default dependencies, run in workerd (the Workers runtime) through miniflare.
// rates.test.ts passes a fake fetch, so it can't see how the runtime treats the real one: passing
// `fetchFn: fetch` and calling deps.fetchFn(...) throws "Illegal invocation" there, and every
// /rates answered 503. Only the ECB request is answered locally (outboundService); nothing leaves.
import { describe, it, expect, afterAll } from "vitest";
import { build } from "esbuild";
import { Miniflare } from "miniflare";
import { fileURLToPath } from "node:url";
import { ECB_URL } from "../src/rates";

const xml = `<?xml version="1.0" encoding="UTF-8"?>
<gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
  <Cube><Cube time='2026-12-24'><Cube currency='USD' rate='1.0412'/></Cube></Cube>
</gesmes:Envelope>`;

let mf: Miniflare | undefined;
afterAll(async () => { await mf?.dispose(); });

describe("GET /rates in workerd, with the Worker's own fetch", () => {
  it("answers 200 with the rate", async () => {
    // The real handle() and its default ratesDeps; only App Check is stubbed (no token to sign).
    const bundle = await build({
      stdin: {
        contents: `import { handle } from "./src/index";
          export default { fetch: (req, env) => handle(req, env, async () => true) };`,
        resolveDir: fileURLToPath(new URL("..", import.meta.url)),
        loader: "ts",
      },
      bundle: true, format: "esm", platform: "neutral", target: "es2022", write: false,
    });
    const asked: string[] = [];
    mf = new Miniflare({
      workers: [{
        config: {
          name: "tin-backup",
          compatibilityDate: "2026-08-02",
          manifest: { mainModule: "index.js", modules: { "index.js": { type: "esm", contents: bundle.outputFiles[0].text } } },
        },
        dev: {
          outboundService: {
            type: "fetcher",
            handler: (req: any) => {
              asked.push(req.url);
              return req.url === ECB_URL ? new Response(xml) : new Response("", { status: 404 });
            },
          },
        },
      }],
    } as any);
    const res = await mf.dispatchFetch("https://backup.test/rates", { headers: { "X-Firebase-AppCheck": "t" } });
    const body = await res.text();
    expect(res.status, body).toBe(200);
    expect(JSON.parse(body)).toMatchObject({ usdPerEur: 1.0412, date: "2026-12-24", stale: false });
    expect(asked).toEqual([ECB_URL]);
  }, 60_000);
});
