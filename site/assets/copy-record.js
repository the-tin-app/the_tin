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

import { esc } from "./list-render.js";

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

const GRADERS = { psa: "PSA", bgs: "BGS", cgc: "CGC", sgc: "SGC", tag: "TAG", other: "Other grader" };
const VIA = { pulled: "Pulled", bought: "Bought", traded: "Traded", gift: "Gift" };
const CONDITIONS = { NM: "Near Mint", LP: "Lightly Played", MP: "Moderately Played", HP: "Heavily Played", DMG: "Damaged" };

/** The record panel's inner HTML. Every value is escaped; unknown codes are dropped, not shown. */
export function renderCopyRecord(r) {
  const rows = [];
  const row = (k, v) => { if (v) rows.push(`<dt>${esc(k)}</dt><dd>${esc(v)}</dd>`); };
  row("Copy ID", r.i);
  if (r.gr || r.g || r.gl) {
    const grader = GRADERS[r.gr] || "";
    row("Grade", [grader, r.gl || r.g].filter(Boolean).join(" "));
  }
  row("Cert", r.cert);
  row("Condition", CONDITIONS[r.d]);
  if (CONDITIONS[r.d0]) row("When acquired", CONDITIONS[r.d0]);
  const via = VIA[r.via];
  if (via) row("How it was got", r.from && r.via === "pulled" ? `${via} from ${r.from}` : via);
  row("Since", r.on);
  const history = Array.isArray(r.h) ? r.h.map(historyLine).filter(Boolean) : [];
  const historyHTML = history.length ? `<h3>History</h3><ol class="history">${history.join("")}</ol>` : "";
  return `<h2>Owner's record</h2>
<dl>${rows.join("")}</dl>${historyHTML}
<p class="note">Written by the card's owner in The Tin, as of ${esc(r.pub)}. Condition is their own
opinion, not a grading company's. A cert number can be checked on the grader's own site.</p>`;
}

const DAY = /^\d{4}-\d{2}-\d{2}$/;

/** One public history event (CopyTimeline.publishable): sent, graded, condition. */
export function historyLine(ev) {
  if (!ev || !DAY.test(ev.at || "")) return "";
  const grader = GRADERS[ev.gr];
  let text;
  if (ev.k === "sent") text = grader ? `Sent to ${grader} for grading` : "Sent for grading";
  else if (ev.k === "graded") text = ["Graded", ev.gl || ev.g, grader && `by ${grader}`].filter(Boolean).join(" ");
  else if (ev.k === "condition" && CONDITIONS[ev.d]) text = `Condition now ${CONDITIONS[ev.d]}`;
  else return "";
  return `<li><span>${esc(ev.at)}</span> ${esc(text)}</li>`;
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
