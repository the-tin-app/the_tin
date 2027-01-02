import assert from "node:assert/strict";
import zlib from "node:zlib";
import { randomBytes, createCipheriv } from "node:crypto";
import { openShare, parseLink, renderLiveList, aadFor } from "../assets/live-list.js";
import { artURL, renderBinder, renderCardDetail, renderCollection, ART_HOSTS } from "../assets/list-render.js";
import { renderShellHTML, onRequest } from "../functions/l/[id].js";

// An independent encoder (node:crypto, not WebCrypto) so the test checks the FORMAT, not one
// implementation against itself. This is what LiveShare.swift produces with CryptoKit.
const b64url = (buf) => Buffer.from(buf).toString("base64url");
function seal(payload, keyBytes, id) {
  const nonce = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", keyBytes, nonce);
  cipher.setAAD(Buffer.from(`thetin-share-v1:${id}`, "utf8"));
  const gz = zlib.gzipSync(Buffer.from(JSON.stringify(payload), "utf8"));
  const ct = Buffer.concat([cipher.update(gz), cipher.final()]);
  return Buffer.concat([Buffer.from([1]), nonce, ct, cipher.getAuthTag()]);
}

const id = b64url(randomBytes(16));
const keyBytes = randomBytes(32);
const key = b64url(keyBytes);
assert.equal(id.length, 22);
assert.equal(key.length, 43);

const payload = {
  v: 1, k: "want",
  i: [{ c: "base1-4", n: "Charizard", s: "Base Set", p: "high", t: 250 }, { c: "swsh7-215" }],
};

// --- decrypting ----------------------------------------------------------

assert.deepEqual(await openShare(seal(payload, keyBytes, id), key, id), payload, "round-trips");

await assert.rejects(() => openShare(seal(payload, randomBytes(32), id), key, id), "wrong key rejected");
// The id is bound in as AAD: the same blob filed under another id must not open.
await assert.rejects(() => openShare(seal(payload, keyBytes, id), key, b64url(randomBytes(16))), "id bound");
const tampered = seal(payload, keyBytes, id); tampered[20] ^= 1;
await assert.rejects(() => openShare(tampered, key, id), "tamper rejected");
const v2 = seal(payload, keyBytes, id); v2[0] = 2;
await assert.rejects(() => openShare(v2, key, id), "unknown version rejected");
await assert.rejects(() => openShare(seal({ v: 1, k: "want" }, keyBytes, id), key, id), "shape validated");
assert.equal(new TextDecoder().decode(aadFor("x")), "thetin-share-v1:x");

// --- parsing the link -----------------------------------------------------

assert.deepEqual(parseLink(`/l/${id}`, `#${key}`), { id, key });
assert.deepEqual(parseLink(`/l/${id}/`, `#${key}`), { id, key }, "trailing slash tolerated");
assert.equal(parseLink(`/l/${id}`, ""), null, "no key");
assert.equal(parseLink(`/l/${id}`, `#${key.slice(0, 30)}`), null, "truncated key");
assert.equal(parseLink("/l/short", `#${key}`), null, "bad id");

// --- rendering ------------------------------------------------------------

const { title, items } = renderLiveList(payload);
assert.equal(title, "2 cards wanted");
assert.match(items, /Charizard/);
assert.match(items, /target \$250\.00/);

// --- a shared binder: pages of pockets, in the shape the app sent ----------------------------------
const binder = {
  v: 1, k: "binder", b: { n: "Sky <b>binder</b>", r: 2, c: 2, h: 3 },
  i: [{ c: "swsh7-215", n: "Rayquaza VMAX", s: "Evolving Skies", u: "215", a: "en/swsh/swsh7/215", o: 0 },
      { c: "swsh7-94", n: "Umbreon V", u: "94", v: "Reverse Holo", o: 9 }],
};
const shownBinder = renderLiveList(binder);
assert.equal(shownBinder.title, "Sky <b>binder</b>", "the title is set as text, never as HTML");
assert.match(shownBinder.items, /Page 1<\/h2>[\s\S]*Rayquaza VMAX[\s\S]*Page 3<\/h2>[\s\S]*Umbreon V/);
assert.doesNotMatch(shownBinder.items, /Page 2</, "an empty page is skipped");
assert.equal(shownBinder.items.match(/class="art none empty"/g).length, 6, "2x2 pages show their empty pockets");
assert.match(shownBinder.items, /Reverse Holo/);
assert.match(shownBinder.items, /data-i="1"/, "a pocket opens its own card");
assert.doesNotMatch(renderCardDetail(binder.i[0]), /Copies/, "a pocket isn't a count of copies");
const hostile = renderBinder({ k: "binder", b: { r: 1e9, c: "3\"><script>" }, i: [
  { c: "a", o: 1e12 }, { c: "b", o: -1 }, { c: "c", o: 1.5 }, { c: "d" }, { c: "<img src=x>", o: 1 }, { c: "e", o: 1 }, null] });
assert.doesNotMatch(hostile, /<script|<img/);
assert.equal(hostile.match(/<li class="tile">/g).length, 15, "page size is clamped to 5 rows of the default 3");
assert.equal(hostile.match(/<button/g).length, 1, "bad positions are dropped and a pocket holds one card");
assert.equal(renderLiveList({ k: "binder", i: [] }).title, "A shared binder");
const evil = renderLiveList({ k: "trade", i: [{ c: "x", n: "<img src=x onerror=alert(1)>", q: 2, d: "NM" }] });
assert.doesNotMatch(evil.items, /<img/, "names are escaped");
assert.equal(evil.title, "1 card up for trade");

// --- the shell ------------------------------------------------------------

const html = renderShellHTML({ origin: "https://thetinapp.com", api: "https://backupthetin.reyes.ai" });
assert.match(html, /noindex/);
assert.match(html, /data-api="https:\/\/backupthetin\.reyes\.ai"/);
assert.match(html, /src="\/assets\/live-list\.js\?v=[0-9a-f]{12}"/, "a stamped script URL, never the bare cached name");
// The shell must not differ by id: it can't know the list, and must not pretend to.
assert.doesNotMatch(html, /cards wanted|up for trade/);

const res = await onRequest({ request: new Request(`https://thetinapp.com/l/${id}`), env: {} });
assert.equal(res.status, 200);
const csp = res.headers.get("content-security-policy");
assert.match(csp, /connect-src https:\/\/backupthetin\.reyes\.ai(;|$)/);
assert.match(csp, /script-src 'self'/);
// Images: our own origin plus the two catalog art hosts, nothing else, and no referrer to them.
assert.match(csp, /img-src 'self' https:\/\/assets\.tcgdex\.net https:\/\/tcgplayer-cdn\.tcgplayer\.com(;|$)/);
assert.match(html, /<meta name="referrer" content="no-referrer">/);
assert.equal(res.headers.get("cache-control"), "no-cache", "a cached shell would keep naming old scripts");
assert.equal(res.headers.get("x-robots-tag"), "noindex, nofollow");

// --- the cross-platform vector -------------------------------------------
// Same bytes as LiveShareTests.testOpensTheCrossPlatformVector. If either side changes the format,
// one of the two fails.
const vector = {
  id: "dGhldGluLXZlY3Rvci0x00",
  key: "BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc",
  blob: "AQkJCQkJCQkJCQkJCTgOjJS+8MFhoGHe8Cfg45/A8LKs5bPIRbcSYzm1XYr9Gqmt8UCaldsmLSKWMjvAHhyFe/2bJAx6u5lxTGg3FqZSs5YvK/L6/gpaypX/Yq6OZoiKr8f6N/mOSFVH2F4XOANx1ALlygMyqJOojlCFb5JgAEg=",
};
assert.deepEqual(
  await openShare(Buffer.from(vector.blob, "base64"), vector.key, vector.id),
  { i: [{ c: "base1-4", n: "Charizard", p: "high", s: "Base Set", t: 250 }], k: "want", v: 1 },
  "opens the vector the Swift tests open",
);

// --- a whole collection (the read-only web viewer) ------------------------------------------------
{
  const tin = {
    v: 1, k: "collection",
    i: [
      { c: "base1-4", n: "Charizard", s: "Base Set", q: 2, d: "nm", b: "Grails" },
      { c: "base1-2", n: "Blastoise", s: "Base Set", q: 1, d: "lp", g: "PSA 9", b: "Grails" },
      { c: "sv1-1", n: "<b>Sprigatito</b>", q: 3, d: "nm" },
    ],
  };
  // Through the real format, so the collection kind survives the same seal/open as a list.
  const tinId = b64url(randomBytes(16));
  const opened = await openShare(seal(tin, keyBytes, tinId), key, tinId);
  const { title, items } = renderLiveList(opened);
  assert.equal(title, "A tin of 6 cards", "counts copies, not rows");
  assert.equal((items.match(/class="div"/g) || []).length, 2, "one heading per divider");
  assert.ok(items.indexOf("Grails") < items.indexOf("Charizard"));
  assert.ok(items.includes("No divider"));
  assert.ok(items.includes("PSA 9") && !items.includes("LP"), "a grade replaces the raw condition");
  assert.ok(items.includes("×2") && items.includes("NM"));
  assert.ok(!items.includes("$"), "a collection link never shows a price");
  assert.ok(!items.includes("<b>Sprigatito"), "names are escaped");
  assert.equal(renderLiveList({ k: "collection", i: [{ c: "x" }] }).title, "A tin of 1 card");
  // A divider that comes back later in the payload joins its first section, not a second heading.
  const mixed = renderCollection({ k: "collection", i: [
    { c: "a", b: "Binder", q: 2 }, { c: "b", b: "Slabs" }, { c: "c", b: "Binder" }] });
  assert.equal((mixed.match(/class="div"/g) || []).length, 2);
  assert.ok(mixed.includes("Binder <span class=\"cnt\">3 cards</span>"));
}

// --- card art and the richer tin page -------------------------------------------------------------
{
  // Art addresses are BUILT from a checked path or product number: nothing in a payload can name
  // another host, a scheme, or climb out of the art folder.
  assert.equal(artURL({ a: "en/swsh/swsh7/215" }), "https://assets.tcgdex.net/en/swsh/swsh7/215/low.webp");
  assert.equal(artURL({ a: "en/sv/sv03.5/199" }, "large"), "https://assets.tcgdex.net/en/sv/sv03.5/199/high.webp");
  assert.equal(artURL({ x: 517045 }), "https://tcgplayer-cdn.tcgplayer.com/product/517045_200w.jpg");
  assert.equal(artURL({ x: 517045 }, "large"), "https://tcgplayer-cdn.tcgplayer.com/product/517045_in_800x800.jpg");
  for (const evil of [
    { a: "https://evil.example/x/y/z" }, { a: "//evil.example/a/b/c" }, { a: "en/swsh/../../../x" },
    { a: "en/swsh/swsh7/../evil" }, { a: 'en/swsh/swsh7/1"onerror="x' }, { a: "en/swsh/swsh7" },
    { a: "en/swsh/swsh7/215?x=1" }, { a: "en/swsh/swsh7/2 15" }, { a: ["en/swsh/swsh7/215"] },
    { x: "123" }, { x: -1 }, { x: 1.5 }, { x: 1e12 }, { x: "1 onerror=x" }, {},
  ]) assert.equal(artURL(evil), null, `no art for ${JSON.stringify(evil)}`);
  for (const host of ART_HOSTS) assert.match(host, /^https:\/\/[a-z0-9.-]+$/);

  const tin = {
    v: 1, k: "collection",
    i: [
      { c: "swsh7-215", n: "Rayquaza VMAX", s: "Evolving Skies", u: "215", v: "Holo", a: "en/swsh/swsh7/215",
        q: 1, d: "nm", b: "Binder" },
      { c: "sv1-1", n: "Sprigatito", s: "Scarlet & Violet", u: "1", v: "Reverse Holo", x: 478053, q: 4, d: "lp",
        b: "Binder" },
      { c: "base1-4", n: "Charizard", s: "Base Set", u: "4", g: "PSA 9", a: "https://evil.example/a/b/c", b: "Slabs" },
    ],
  };
  const { title, items } = renderLiveList(tin);
  assert.equal(title, "A tin of 6 cards", "the app's own count: copies, sold cards already left out");
  assert.equal((items.match(/<li class="tile">/g) || []).length, 3);
  assert.ok(items.includes('src="https://assets.tcgdex.net/en/swsh/swsh7/215/low.webp"'));
  assert.ok(items.includes('src="https://tcgplayer-cdn.tcgplayer.com/product/478053_200w.jpg"'));
  assert.ok(!items.includes("evil.example"), "a crafted art value loads nothing");
  assert.equal((items.match(/loading="lazy"/g) || []).length, 2);
  assert.equal((items.match(/referrerpolicy="no-referrer"/g) || []).length, 2);
  assert.equal((items.match(/class="art none"/g) || []).length, 1, "no art: the placeholder shows");
  assert.ok(items.includes("Evolving Skies · #215") && items.includes("Reverse Holo") && items.includes("×4"));
  assert.ok(items.includes("PSA 9") && items.includes("LP"));
  assert.ok(items.includes("Binder <span class=\"cnt\">5 cards</span>") && items.includes("Slabs <span class=\"cnt\">1 card</span>"));
  assert.ok(!items.includes("$"), "still no prices");

  const detail = renderCardDetail(tin.i[1]);
  assert.ok(detail.includes("478053_in_800x800.jpg"), "the larger view loads the larger art");
  assert.ok(detail.includes("<dt>Printing</dt><dd>Reverse Holo</dd>") && detail.includes("<dt>Copies</dt><dd>4</dd>"));
  assert.ok(!renderCardDetail({ c: "x", n: "<img src=x>" }).includes("<img src=x>"), "escaped");

  // Want and trade links render exactly as before: no tiles, no art.
  const want = renderLiveList({ k: "want", i: [{ c: "base1-4", n: "Charizard", a: "en/base/base1/4", x: 1 }] });
  assert.ok(!want.items.includes("<img") && !want.items.includes("tile"));
}
console.log("live-list: art, grid and detail checks passed");
