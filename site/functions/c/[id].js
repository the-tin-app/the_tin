// Cloudflare Pages Function: GET /c/:id
// Renders per-card Open Graph tags from the query string the app writes at share time.
// No catalog lookup — the share URL carries name/set/img, so this stays public & stateless.

import { ASSET_VERSIONS } from "../../assets/asset-versions.js";

function esc(s) {
  return String(s ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

// A printed label's `p` and `c` (see LabelPayload.swift).
//
// CONDITIONS is a strict allowlist and is the sanitiser for `c`: CardCondition is a closed enum,
// so a value outside it is meaningless and gets DROPPED rather than shown.
//
// PRINTINGS is only a DISPLAY map, and deliberately not a gate. CardVariant stopped being an enum
// — an unrecognised printing is a print run ("Cosmos Holo", "World Championship Decks 2004") and
// is real information the sticker carries, so dropping it would strip the one fact that
// distinguishes that copy. Unmapped values pass through `esc()`, which is the same treatment the
// name and set on this page have always had, so it is no new exposure — but it IS why the length
// cap below exists: escaped text can't inject, it can still be used to shout.
const PRINTINGS = {
  regular: "Regular",
  holo: "Holo",
  reverseHolo: "Reverse Holo",
  firstEdition: "1st Edition",
};
const CONDITIONS = { NM: "NM", LP: "LP", MP: "MP", HP: "HP", DMG: "DMG" };
const MAX_PRINTING = 40;   // the longest real print-run name is well under this

function printingLabel(p) {
  if (!p) return "";
  if (PRINTINGS[p]) return PRINTINGS[p];
  return p.length <= MAX_PRINTING ? p : "";
}

const DEFAULT_API = "https://backupthetin.reyes.ai";
// A copy ID, as CopyID.format writes it. Only its presence matters here: it says this sticker
// belongs to a copy that MAY have a published record, so the page loads the script that looks.
const COPY_ID = /^TT-[0-9A-Z]{4}-[0-9A-Z]{4}$/;

export function renderCardHTML({ id, name, set, img, origin, printing, condition, copyId, api }) {
  const title = [name, set].filter(Boolean).join(" · ") || "The Tin";
  const canonical = `${origin}/c/${encodeURIComponent(id)}`;
  const ogImage = img ? `<meta property="og:image" content="${esc(img)}">` : "";
  const cardArt = img ? `<img class="art" src="${esc(img)}" alt="${esc(name)}">` : "";
  // What the sticker says about this particular copy. Absent for a plain share link, and absent
  // for a label whose values we don't recognise — the card itself still renders either way.
  const copy = [printingLabel(printing), CONDITIONS[condition]].filter(Boolean).join(" · ");
  const copyLine = copy ? `<p class="copy">${esc(copy)}</p>` : "";
  // Hidden and empty until assets/copy-record.js finds a PUBLISHED record for this sticker; an
  // unpublished card's page is byte-for-byte the ordinary one plus this empty element.
  const hasCopy = COPY_ID.test(copyId || "");
  const record = hasCopy
    ? `<section id="record" class="record" hidden data-api="${esc(api || DEFAULT_API)}"></section>
<script type="module" src="/assets/copy-record.js?v=${ASSET_VERSIONS["copy-record.js"]}"></script>`
    : "";
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(title)} — The Tin</title>
<link rel="canonical" href="${esc(canonical)}">
<meta property="og:type" content="website">
<meta property="og:title" content="${esc(title)}">
<meta property="og:description" content="Shared from The Tin — a free, open-source Pokémon TCG collection tracker.">
<meta property="og:url" content="${esc(canonical)}">
${ogImage}
<meta name="twitter:card" content="summary_large_image">
<meta name="theme-color" content="#12213f">
<link rel="icon" href="/assets/favicon.png" type="image/png">
<style>
  body{margin:0;font-family:-apple-system,system-ui,sans-serif;background:#12213f;color:#f4f6fb;
       min-height:100vh;display:flex;align-items:center;justify-content:center;padding:24px}
  .card{max-width:360px;text-align:center}
  .art{width:100%;max-width:280px;border-radius:12px;box-shadow:0 8px 30px rgba(0,0,0,.4)}
  h1{font-size:1.4rem;margin:18px 0 4px}
  .meta{margin:0 0 22px}
  .set{color:#aeb9d4;margin:0}
  .copy{color:#f4c542;font-weight:600;margin:4px 0 0;font-size:.95rem}
  .cta{display:inline-block;background:#f4c542;color:#12213f;font-weight:600;
       text-decoration:none;padding:12px 20px;border-radius:10px}
  .foot{margin-top:16px;font-size:.8rem;color:#8794b4}
  .foot a{color:#aeb9d4}
  .record{text-align:left;background:rgba(255,255,255,.06);border-radius:12px;padding:14px 16px;margin:0 0 22px}
  .record h2{font-size:1rem;margin:0 0 8px;color:#f4c542}
  .record dl{display:grid;grid-template-columns:auto 1fr;gap:4px 12px;margin:0;font-size:.9rem}
  .record dt{color:#aeb9d4}.record dd{margin:0}
  .record h3{font-size:.9rem;margin:12px 0 4px;color:#aeb9d4}
  .record .history{margin:0;padding-left:18px;font-size:.85rem}
  .record .history span{color:#8794b4}
  .record .history small{color:#8794b4}
  .record .history .gap{list-style:none;font-size:.75rem;color:#8794b4;font-style:italic}
  .record .hint{font-size:.75rem;color:#8794b4;margin:4px 0 0}
  .record .note{font-size:.75rem;color:#8794b4;margin:10px 0 0}
</style>
</head>
<body>
<main class="card">
  ${cardArt}
  <h1>${esc(name || "A trading card")}</h1>
  <div class="meta"><p class="set">${esc(set)}</p>${copyLine}</div>
  ${record}
  <a class="cta" href="https://apps.apple.com/app/id6788516920">Download on the App Store</a>
  <p class="foot">Shared from <a href="${esc(origin)}/">The Tin</a> — free, open-source TCG card tracker.</p>
</main>
</body>
</html>`;
}

export function onRequest(context) {
  const url = new URL(context.request.url);
  const html = renderCardHTML({
    id: context.params.id,
    name: url.searchParams.get("n") || "",
    set: url.searchParams.get("set") || "",
    img: url.searchParams.get("img") || "",
    origin: url.origin,
    // From a printed label. `v` and `e` are deliberately ignored: the format version means
    // nothing to a stateless page, and an entry id is device-local and can never resolve here.
    printing: url.searchParams.get("p") || "",
    condition: url.searchParams.get("c") || "",
    copyId: url.searchParams.get("i") || "",
    api: context.env?.SHARE_API || DEFAULT_API,
  });
  const headers = { "content-type": "text/html; charset=utf-8", "cache-control": "public, max-age=3600" };
  if (COPY_ID.test(url.searchParams.get("i") || "")) {
    // This page may hold a record key from the fragment: same lock-down as /l/, except card art
    // comes from the catalog CDN, so images may load from any https origin.
    headers["content-security-policy"] = [
      "default-src 'none'",
      "script-src 'self'",
      "style-src 'unsafe-inline'",
      `connect-src ${new URL(context.env?.SHARE_API || DEFAULT_API).origin}`,
      "img-src 'self' https:",
      "base-uri 'none'",
      "form-action 'none'",
      "frame-ancestors 'none'",
    ].join("; ");
    headers["referrer-policy"] = "no-referrer";
  }
  return new Response(html, { headers });
}
