// The owner's record on a printed label: /c/<card>?…&i=<copyId>#r=<id>.<key>. Runs in the browser.
//
// A copy's record exists on the server only while its owner PUBLISHES it (COPIES.md §4). Until
// then — or after they unpublish — /copy/<id> is a 404 and this script does nothing at all: the
// scan shows the ordinary card page it always did. That is how a label printed before publishing
// starts working after it, with no reprint.
//
// Wire format (mirrors ios/.../CopyPublishing.swift — change both or neither):
//   blob      = 0x01 || nonce(12) || AES-256-GCM ciphertext || tag(16)
//   AAD       = UTF-8 "thetin-copy-v1:" + id
//   plaintext = gzip(JSON CopyRecord)

import { esc } from "./list-render.js?v=a282a8ef7083";

const FORMAT_V1 = 0x01;
const ID = /^[A-Za-z0-9_-]{22}$/;
const KEY = /^[A-Za-z0-9_-]{43}$/;

function base64urlToBytes(s) {
  const padded = s.replaceAll("-", "+").replaceAll("_", "/");
  const binary = atob(padded + "=".repeat((4 - (padded.length % 4)) % 4));
  return Uint8Array.from(binary, (c) => c.charCodeAt(0));
}

/** `#r=<id>.<key>` → `{ id, key }`, or null. */
export function parseRecordFragment(hash) {
  const m = /^#?r=([^.]+)\.(.+)$/.exec(hash || "");
  if (!m || !ID.test(m[1]) || !KEY.test(m[2])) return null;
  return { id: m[1], key: m[2] };
}

export function copyAAD(id) {
  return new TextEncoder().encode(`thetin-copy-v1:${id}`);
}

export async function openCopyRecord(blob, key, id) {
  const bytes = new Uint8Array(blob);
  if (bytes.length < 1 + 12 + 16 || bytes[0] !== FORMAT_V1) throw new Error("unknown format");
  const cryptoKey = await crypto.subtle.importKey("raw", base64urlToBytes(key), "AES-GCM", false, ["decrypt"]);
  const plain = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: bytes.slice(1, 13), additionalData: copyAAD(id) },
    cryptoKey,
    bytes.slice(13),
  );
  const stream = new Blob([plain]).stream().pipeThrough(new DecompressionStream("gzip"));
  const record = JSON.parse(await new Response(stream).text());
  if (!record || typeof record.i !== "string" || typeof record.c !== "string") throw new Error("malformed record");
  return record;
}

// Wording mirrors ios/.../CopyRecordText.swift; tests/copy-record.test.mjs checks the shared
// fixture (tests/fixtures/copy-record-story.json) that the Swift tests check too.
const GRADERS = { psa: "PSA", bgs: "BGS", cgc: "CGC", sgc: "SGC", tag: "TAG", ace: "ACE", other: "Other grader" };
const CONDITIONS = { NM: "Near Mint", LP: "Lightly Played", MP: "Moderately Played", HP: "Heavily Played", DMG: "Damaged" };
const DAY = /^\d{4}-\d{2}-\d{2}$/;

/** "Pulled from Evolving Skies Booster Box", "Bought"… null when how is unknown. */
export function viaTitle(via, from) {
  if (via === "pulled") return from ? `Pulled from ${from}` : "Pulled";
  if (via === "bought") return "Bought";
  if (via === "traded") return "Traded for";
  if (via === "gift") return "Received as a gift";
  return from ? `Pulled from ${from}` : null;
}

/** "3 yr 2 mo later" between two yyyy-MM-dd days (UTC); null under two days. */
export function gap(a, b) {
  const [ya, ma, da] = a.split("-").map(Number);
  const [yb, mb, db] = b.split("-").map(Number);
  if (Date.UTC(yb, mb - 1, db) <= Date.UTC(ya, ma - 1, da)) return null;
  let months = (yb - ya) * 12 + (mb - ma);
  if (db < da) months -= 1;
  if (months <= 0) {
    const days = Math.round((Date.UTC(yb, mb - 1, db) - Date.UTC(ya, ma - 1, da)) / 86400000);
    return days < 2 ? null : `${days} days later`;
  }
  const y = Math.floor(months / 12), m = months % 12;
  return [y > 0 ? `${y} yr` : null, m > 0 ? `${m} mo` : null].filter(Boolean).join(" ") + " later";
}

/** One public history event → `{ day, text, detail }`, or null for anything unreadable. */
export function historyWords(ev, r) {
  if (!ev || !DAY.test(ev.at || "")) return null;
  const grader = GRADERS[ev.gr];
  const condition = CONDITIONS[ev.d];
  let text, detail = null;
  if (ev.k === "acquired") {
    text = viaTitle(ev.via, ev.via === "pulled" ? r?.from : null) || "Acquired";
    detail = condition ? `${condition} (owner's opinion)` : null;
  } else if (ev.k === "sent") {
    text = grader ? `Sent to ${grader} for grading` : "Sent for grading";
    detail = condition ? `Sent as ${condition}` : null;
  } else if (ev.k === "graded") {
    text = ["Graded", ev.gl || ev.g, grader && `by ${grader}`].filter(Boolean).join(" ");
  } else if (ev.k === "condition" && condition) {
    text = `Condition now ${condition}`;
  } else return null; // a kind from a newer build: left out, not guessed at
  return { day: ev.at, text, detail };
}

/** The history as lines with the gap since the one before — CopyRecordText.history. */
export function historyLines(r) {
  const out = [];
  let last = null;
  for (const ev of Array.isArray(r.h) ? r.h : []) {
    const w = historyWords(ev, r);
    if (!w) continue;
    out.push({ ...w, gap: last ? gap(last, w.day) : null });
    last = w.day;
  }
  return out;
}

/** The facts at the top — CopyRecordText.rows. */
export function recordRows(r) {
  const rows = [];
  const row = (label, value) => { if (value) rows.push({ label, value }); };
  row("Copy ID", r.i);
  if (r.gr || r.g || r.gl) row("Grade", [GRADERS[r.gr], r.gl || r.g].filter(Boolean).join(" "));
  row("Cert", r.cert);
  row("Condition", CONDITIONS[r.d]);
  const lines = historyLines(r);
  const opensWithAcquisition = lines.length > 0 && Array.isArray(r.h) && r.h[0]?.k === "acquired";
  if (!opensWithAcquisition) {
    if (CONDITIONS[r.d0]) row("When acquired", CONDITIONS[r.d0]);
    const via = ["pulled", "bought", "traded", "gift"].includes(r.via) ? viaTitle(r.via, r.via === "pulled" ? r.from : null) : null;
    row("How it was got", via);
    row("Since", r.on);
  }
  return rows;
}

export function certHint(r) {
  if (!r.cert) return null;
  const g = GRADERS[r.gr];
  return g && g !== "Other grader" ? `Check this number on ${g}'s website.` : "Check this number on the grader's website.";
}

/** The record panel's inner HTML. Every value is escaped; unknown codes are dropped, not shown. */
export function renderCopyRecord(r) {
  const rows = recordRows(r).map(({ label, value }) => `<dt>${esc(label)}</dt><dd>${esc(value)}</dd>`);
  const hint = certHint(r);
  const history = historyLines(r).map(historyLine);
  const historyHTML = history.length
    ? `<h3>History, as recorded by the owner</h3><ol class="history">${history.join("")}</ol>` : "";
  return `<h2>Owner's record</h2>
<dl>${rows.join("")}</dl>${hint ? `<p class="hint">${esc(hint)}</p>` : ""}${historyHTML}
<p class="note">Written by the card's owner in The Tin, as of ${esc(r.pub)}. The Tin doesn't check it.
Condition is the owner's opinion, not a grading company's.</p>`;
}

/** One history line's HTML. */
export function historyLine(line) {
  const gapHTML = line.gap ? `<li class="gap">${esc(line.gap)}</li>` : "";
  const detail = line.detail ? ` <small>· ${esc(line.detail)}</small>` : "";
  return `${gapHTML}<li><span>${esc(line.day)}</span> ${esc(line.text)}${detail}</li>`;
}

// ---- browser only below -------------------------------------------------------------------------

async function boot(section) {
  const link = parseRecordFragment(location.hash);
  if (!link) return;
  let res;
  try {
    res = await fetch(`${section.dataset.api}/copy/${link.id}`, { cache: "no-store" });
  } catch { return; }
  if (!res.ok) return; // 404 = not published: the ordinary card page stays as it is.
  try {
    section.innerHTML = renderCopyRecord(await openCopyRecord(await res.arrayBuffer(), link.key, link.id));
    section.hidden = false;
  } catch { /* wrong key or tampered: show nothing rather than something wrong */ }
}

if (typeof document !== "undefined") {
  const section = document.getElementById("record");
  if (section?.dataset.api) boot(section);
}
