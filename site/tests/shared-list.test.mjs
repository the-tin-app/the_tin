import assert from "node:assert/strict";
import zlib from "node:zlib";
import { readFile } from "node:fs/promises";
import { renderListHTML, renderErrorHTML, decodePayload, base64urlToBytes } from "../functions/l.js";

function encode(payload) {
  const gz = zlib.gzipSync(Buffer.from(JSON.stringify(payload), "utf8"), { level: 9 });
  return gz.toString("base64").replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

const origin = "https://thetinapp.com";

// --- decoding -------------------------------------------------------------

const wantPayload = {
  v: 1,
  k: "want",
  i: [
    { c: "base1-4", n: "Charizard", s: "Base Set", p: "high", t: 250 },
    { c: "swsh7-215", n: "Rayquaza VMAX", s: "Evolving Skies" },
  ],
};
assert.deepEqual(await decodePayload(encode(wantPayload)), wantPayload, "round-trips a want list");

// base64url padding is stripped at all four remainders; decoding must restore it
for (let n = 1; n <= 8; n++) {
  const bytes = new Uint8Array(n).fill(0xab);
  const b64url = Buffer.from(bytes).toString("base64")
    .replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
  assert.deepEqual([...base64urlToBytes(b64url)], [...bytes], `padding restored for ${n} bytes`);
}

// Garbage must reject, not throw something unhandled or render a half-page
await assert.rejects(() => decodePayload("not-a-payload"), "garbage rejected");
// Valid gzip, wrong shape (no items array)
await assert.rejects(() => decodePayload(encode({ v: 1, k: "want" })), "shape validated");

// --- rendering ------------------------------------------------------------

const wantHTML = renderListHTML({ payload: wantPayload, origin });
assert.ok(wantHTML.includes("2 cards wanted"), "headline counts the cards");
assert.ok(wantHTML.includes("Charizard") && wantHTML.includes("Base Set"), "names and sets shown");
assert.ok(wantHTML.includes("will pay up to $250.00"), "max price reads as what they'll pay");
assert.ok(!wantHTML.includes("target"), "the old 'target' wording is gone");
assert.ok(wantHTML.includes('class="pri high"'), "priority rendered");

const tradeHTML = renderListHTML({
  payload: { v: 1, k: "trade", i: [{ c: "base1-4", n: "Charizard", s: "Base Set", q: 3, d: "NM" }] },
  origin,
});
assert.ok(tradeHTML.includes("1 card up for trade"), "trade headline, singular");
assert.ok(tradeHTML.includes("×3") && tradeHTML.includes("NM"), "quantity and condition shown");

// --- v2 fields -------------------------------------------------------------

const v2WantHTML = renderListHTML({
  payload: { v: 2, k: "want", i: [
    { c: "base1-4", n: "Charizard", t: 250, m: "LP" },
    { c: "base1-2", n: "Blastoise", m: "NM" },
    { c: "base1-15", n: "Venusaur", m: "DMG" },
  ] },
  origin,
});
assert.ok(v2WantHTML.includes("LP or better") && v2WantHTML.includes("NM only"), "condition floor shown");
assert.ok(!v2WantHTML.includes("DMG"), "a DMG floor (any condition) adds nothing");

const v2TradeHTML = renderListHTML({
  payload: { v: 2, k: "trade", i: [
    { c: "base1-4", n: "Charizard", q: 1, d: "NM", a: 300 },
    { c: "base1-2", n: "Blastoise", q: 2, d: "LP", a: 45.5 },
  ] },
  origin,
});
assert.ok(v2TradeHTML.includes("asking $300.00"), "asking price shown");
assert.ok(v2TradeHTML.includes("asking $45.50 each"), "asking price is per copy when there are several");

// A hand-edited link can carry anything; junk prices and conditions are dropped, not printed.
const junkHTML = renderListHTML({
  payload: { v: 2, k: "trade", i: [{ c: "x", a: "300", q: 1 }, { c: "y", a: -1 }] },
  origin,
});
assert.ok(!junkHTML.includes("asking"), "non-numeric or negative asking price ignored");
const junkWantHTML = renderListHTML({
  payload: { v: 2, k: "want", i: [{ c: "x", m: "<b>", t: Infinity }, { c: "y", m: "toString" }] },
  origin,
});
assert.ok(!junkWantHTML.includes("&lt;b&gt;") && !junkWantHTML.includes("will pay"), "junk ignored");
assert.ok(!junkWantHTML.includes("function"), "prototype keys are not condition labels");

// Fields from the other kind are ignored rather than mislabelled.
const crossedHTML = renderListHTML({
  payload: { v: 2, k: "want", i: [{ c: "x", a: 10 }] },
  origin,
});
assert.ok(!crossedHTML.includes("asking"), "a want row never shows an asking price");

// --- old links ---------------------------------------------------------------

// A real v1 link, frozen as bytes (it is the string ShareListTests decodes too). Links already
// posted to Discord will be opened for years: this must keep rendering, under the new wording.
const frozenV1 =
  "H4sIAAAAAAACEy3MwQqCQBRA0V-Rux4hJQnerqJlm4QIosWrBmdQrBxTUvz3iDwfcEY8ch65IVw12CReYqgRtk4bP2hzxxAQNhpslNsWwxPB-cJhaJE0W0zmP4Q-uFWcJtl8HPTzeuug0XG_Ps3PrntUna-LKC-9DUwXQ4nQa_2rOySZvp5br3qVAAAA";
const v1 = await decodePayload(frozenV1);
assert.equal(v1.v, 1, "frozen link is v1");
const v1HTML = renderListHTML({ payload: v1, origin });
assert.ok(v1HTML.includes("will pay up to $250.00"), "v1 link renders with the new wording");

// A v2 link, frozen as bytes. ShareListTests.testDecodesAV2PayloadProducedByTheWebSide decodes
// the same string, so Swift and the page agree on the v2 shape.
const frozenV2 =
  "H4sIAAAAAAACAwXBsQqDQBRFwV-RUz9BjdUtTR0bS0nxdBeUgOCuWET8d2cuVjReOHpVlTEjJs-xLluMgOg_GBvivXha_54Cxo4aIyM6z7EY4sH9NX6II3mIGCdq7gdOPWl2XwAAAA";
const v2 = await decodePayload(frozenV2);
assert.deepEqual(v2, {
  v: 2, k: "trade",
  i: [{ c: "base1-4", n: "Charizard", s: "Base Set", q: 2, d: "NM", a: 300 }],
}, "frozen v2 link decodes");

// A card with no name still renders (falls back to the id) rather than printing "undefined"
const bareHTML = renderListHTML({ payload: { v: 1, k: "want", i: [{ c: "sv1-25" }] }, origin });
assert.ok(bareHTML.includes("sv1-25"), "falls back to the card id");
assert.ok(!bareHTML.includes("undefined"), "no undefined leaks into the page");

// --- privacy --------------------------------------------------------------

// The page must never index, and must not be cached by an intermediary.
assert.ok(wantHTML.includes('name="robots" content="noindex, nofollow"'), "noindex meta present");
// og:image is our own static asset — there is no per-user image to leak.
assert.ok(wantHTML.includes(`content="${origin}/assets/icon-512.png"`), "static og:image");

// --- escaping -------------------------------------------------------------

const nastyHTML = renderListHTML({
  payload: { v: 1, k: "want", i: [{ c: "x", n: '<script>alert(1)</script>', s: '" onload="x' }] },
  origin,
});
assert.ok(!nastyHTML.includes("<script>alert(1)</script>"), "card name is escaped");
assert.ok(nastyHTML.includes("&lt;script&gt;"), "escaped entity present");
assert.ok(!nastyHTML.includes('" onload="x'), "set name can't break out of an attribute");

// --- errors ---------------------------------------------------------------

const errorHTML = renderErrorHTML({ origin });
assert.ok(errorHTML.includes("isn't readable"), "error page explains itself");
assert.ok(errorHTML.includes('content="noindex, nofollow"'), "error page is noindex too");

// --- universal link routing ----------------------------------------------

// A link the app can't be handed is just a web page. `/l` was missing from the AASA the whole time
// the in-app trade route was built and unit-tested against it, so every shared trade link opened
// Safari instead — found by walking the flow on 2026-07-30, not by any test. This is the cheapest
// place to stop that recurring. Note a malformed AASA takes `/c/*` down with it: the file is
// parsed as a whole, so a `JSON.parse` failure here is a total outage of universal links.
const aasa = JSON.parse(
  await readFile(new URL("../.well-known/apple-app-site-association", import.meta.url), "utf8"),
);
const components = aasa.applinks.details.flatMap((d) => d.components ?? []);
assert.ok(
  components.some((c) => c["/"] === "/c/*"),
  "AASA still routes the card preview /c/* to the app",
);
assert.ok(
  components.some((c) => c["/"] === "/l" && c["?"]?.d),
  "AASA routes /l?d=… to the app, or shared trade links only ever open the browser",
);
assert.ok(
  components.some((c) => c["/"] === "/l/*"),
  "AASA routes living links /l/<id> to the app",
);

console.log("shared-list: all assertions passed");
