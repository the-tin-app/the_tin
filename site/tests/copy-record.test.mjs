import assert from "node:assert/strict";
import zlib from "node:zlib";
import { randomBytes, createCipheriv } from "node:crypto";
import { readFileSync } from "node:fs";
import { parseRecordFragment, openCopyRecord, renderCopyRecord, recordRows, historyLines, certHint, gap }
  from "../assets/copy-record.js";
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
// ACE (added 2026-12-26) is named, not shown as "Other grader".
const ace = renderCopyRecord({ ...record, gr: "ace", h: [{ k: "sent", at: "2024-01-02", gr: "ace" }] });
assert.ok(ace.includes("Sent to ACE for grading"), "ACE is a named grader");
assert.ok(withHistory.includes("When acquired") && withHistory.includes("Lightly Played"));
assert.equal((withHistory.match(/<li>/g) || []).length, 2, "unknown kinds and bad dates are dropped");

// The shared story fixture: the same record, opened and read word for word as the app reads it
// (ios/TheTin/Tests/CopyRecordStoryTests.swift checks the same file).
const story = JSON.parse(readFileSync(new URL("./fixtures/copy-record-story.json", import.meta.url), "utf8"));
const fromBlob = await openCopyRecord(Buffer.from(story.sealed.blob, "base64"), story.sealed.key, story.sealed.id);
assert.deepEqual(fromBlob, story.record);
assert.deepEqual(recordRows(story.record), story.expected.rows, "summary rows: how/since are left to the history");
assert.equal(certHint(story.record), story.expected.certHint);
assert.deepEqual(historyLines(story.record), story.expected.history);
const storyPanel = renderCopyRecord(story.record);
assert.ok(storyPanel.includes("History, as recorded by the owner") && storyPanel.includes("doesn't check it"));
assert.ok(storyPanel.includes("3 yr 5 mo later"));
for (const never of ["Binder", "$", "paid", "eBay"]) assert.ok(!storyPanel.includes(never), `never shows ${never}`);
// gap edges
assert.equal(gap("2024-01-01", "2024-01-02"), null);
assert.equal(gap("2024-01-01", "2024-01-20"), "19 days later");
assert.equal(gap("2020-03-15", "2021-03-15"), "1 yr later");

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
