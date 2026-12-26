import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { computeStamps } from "./stamp-assets.mjs";
import { ASSET_VERSIONS } from "../assets/asset-versions.js";
import { renderShellHTML } from "../functions/l/[id].js";
import { renderCardHTML } from "../functions/c/[id].js";

// Every stamp matches the file it names. A failure here means a script changed without a new
// stamp, which is exactly how a cached old script gets paired with a new page.
const read = (name) => readFileSync(new URL(`../assets/${name}`, import.meta.url), "utf8");
for (const [name, expected] of Object.entries(computeStamps())) {
  assert.equal(read(name), expected, `assets/${name} is out of date: run  node tests/stamp-assets.mjs`);
}

// The pages load the stamped URLs, never the bare names a browser may hold from before.
const shell = renderShellHTML({ origin: "https://thetinapp.com", api: "https://api.example" });
assert.ok(shell.includes(`src="/assets/live-list.js?v=${ASSET_VERSIONS["live-list.js"]}"`));
assert.ok(!/src="\/assets\/live-list\.js"/.test(shell));
for (const name of ["live-list.js", "copy-record.js"]) {
  assert.match(read(name), new RegExp(`"\\./list-render\\.js\\?v=${ASSET_VERSIONS["list-render.js"]}"`));
}
const card = renderCardHTML({ id: "sv3pt5-6", name: "Charizard ex", origin: "https://thetinapp.com",
                              copyId: "TT-AB12-CD34" });
assert.ok(card.includes(`src="/assets/copy-record.js?v=${ASSET_VERSIONS["copy-record.js"]}"`));
console.log("asset-versions: all stamps current");
