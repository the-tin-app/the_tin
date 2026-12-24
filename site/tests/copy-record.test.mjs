import assert from "node:assert/strict";
import zlib from "node:zlib";
import { randomBytes, createCipheriv } from "node:crypto";
import { parseRecordFragment, openCopyRecord, renderCopyRecord } from "../assets/copy-record.js";
import { renderCardHTML, onRequest } from "../functions/c/[id].js";

// Independent encoder (node:crypto) — what CopyPublishing.swift produces with CryptoKit.
const b64url = (buf) => Buffer.from(buf).toString("base64url");
function seal(record, keyBytes, id, aadPrefix = "thetin-copy-v1:") {
  const nonce = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", keyBytes, nonce);
  cipher.setAAD(Buffer.from(aadPrefix + id, "utf8"));
  const gz = zlib.gzipSync(Buffer.from(JSON.stringify(record), "utf8"));
  const ct = Buffer.concat([cipher.update(gz), cipher.final()]);
  return Buffer.concat([Buffer.from([1]), nonce, ct, cipher.getAuthTag()]);
}

const id = b64url(randomBytes(16));
const keyBytes = randomBytes(32);
const key = b64url(keyBytes);
const record = {
  v: 1, i: "TT-7K3M-Q9XD", c: "swsh7-215", n: "Umbreon VMAX", d: "NM", g: "10", gr: "tag",
  gl: "Pristine 10", cert: "C123", via: "pulled", from: "Evolving Skies <box>", on: "2023-11-14", pub: "2026-12-23",
};

// fragment parsing
assert.deepEqual(parseRecordFragment(`#r=${id}.${key}`), { id, key });
assert.equal(parseRecordFragment(`#${key}`), null, "a share-link fragment is not a record fragment");
assert.equal(parseRecordFragment(""), null);
assert.equal(parseRecordFragment(`#r=${id}.short`), null);

// decrypting
const opened = await openCopyRecord(seal(record, keyBytes, id), key, id);
assert.deepEqual(opened, record);
await assert.rejects(openCopyRecord(seal(record, keyBytes, id), b64url(randomBytes(32)), id), "wrong key");
await assert.rejects(openCopyRecord(seal(record, keyBytes, id, "thetin-share-v1:"), key, id),
  "a share-link blob can't be passed off as a copy record");

// rendering
const panel = renderCopyRecord(opened);
assert.ok(panel.includes("TAG Pristine 10"), "grader + its own label");
assert.ok(panel.includes("Pulled from Evolving Skies &lt;box&gt;"), "escaped");
assert.ok(panel.includes("Near Mint") && panel.includes("own"), "condition framed as the owner's opinion");
assert.ok(!renderCopyRecord({ ...record, gr: "<script>", d: "bogus" }).includes("<script>"), "unknown codes dropped");

// history: only the public kinds, escaped, dated
const withHistory = renderCopyRecord({ ...record, d0: "NM", d: "LP", h: [
  { k: "sent", at: "2024-01-02", gr: "tag" },
  { k: "graded", at: "2024-03-01", gr: "tag", gl: "Pristine 10 <b>" },
  { k: "moved", at: "2024-04-01" },
  { k: "sent", at: "not-a-date" },
] });
assert.ok(withHistory.includes("Sent to TAG for grading") && withHistory.includes("Pristine 10 &lt;b&gt; by TAG"));
assert.ok(withHistory.includes("When acquired") && withHistory.includes("Lightly Played"));
assert.equal((withHistory.match(/<li>/g) || []).length, 2, "unknown kinds and bad dates are dropped");

// the card page
const plain = renderCardHTML({ id: "swsh7-215", name: "Umbreon", set: "", img: "", origin: "https://thetinapp.com" });
assert.ok(!plain.includes('id="record"') && !plain.includes("copy-record.js"), "no copy ID → ordinary page, no script");
const labelled = renderCardHTML({ id: "swsh7-215", name: "Umbreon", set: "", img: "", origin: "https://thetinapp.com",
  copyId: "TT-7K3M-Q9XD", api: "https://api.example" });
assert.ok(labelled.includes('id="record"') && labelled.includes(" hidden ") && labelled.includes("copy-record.js"));
assert.ok(labelled.includes('data-api="https://api.example"'));

const res = onRequest({ request: new Request("https://thetinapp.com/c/swsh7-215?v=1&i=TT-7K3M-Q9XD"), params: { id: "swsh7-215" }, env: {} });
const csp = res.headers.get("content-security-policy");
assert.ok(csp.includes("connect-src https://backupthetin.reyes.ai") && csp.includes("script-src 'self'"));
const old = onRequest({ request: new Request("https://thetinapp.com/c/swsh7-215?v=1&c=NM"), params: { id: "swsh7-215" }, env: {} });
assert.equal(old.headers.get("content-security-policy"), null, "pages without a copy ID are unchanged");

console.log("copy-record tests passed");
