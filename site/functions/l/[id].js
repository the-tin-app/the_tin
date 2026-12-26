// Cloudflare Pages Function: GET /l/:id — the shell for a LIVING share link (/l/<id>#<key>).
//
// The list itself is not here and cannot be: it is AES-GCM ciphertext on the tin-backup Worker,
// and the key is in the #fragment, which the browser never sends us. So this returns the SAME
// page for every id, and assets/live-list.js fetches and decrypts in the browser. See SHARING.md.
//
// The cost of that, stated plainly: an unfurl crawler (Discord, Facebook) can't run the script or
// see the fragment, so the preview card is generic — "A card list shared from The Tin" — rather
// than "12 cards wanted". Snapshot links (/l?d=…, functions/l.js) still unfurl with the count; the
// app offers both.

import { esc, LIST_CSS, COLLECTION_CSS, ART_HOSTS } from "../../assets/list-render.js";
import { ASSET_VERSIONS } from "../../assets/asset-versions.js";

const DEFAULT_API = "https://backupthetin.reyes.ai";

export function renderShellHTML({ origin, api }) {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Shared list — The Tin</title>
<meta name="robots" content="noindex, nofollow">
<meta name="referrer" content="no-referrer">
<meta property="og:type" content="website">
<meta property="og:title" content="A card list shared from The Tin">
<meta property="og:description" content="A live card list or collection from The Tin — a free, open-source Pokémon TCG collection tracker. Open it to see the cards.">
<meta property="og:image" content="${esc(origin)}/assets/icon-512.png">
<meta name="twitter:card" content="summary">
<meta name="theme-color" content="#12213f">
<link rel="icon" href="/assets/favicon.png" type="image/png">
<style>${LIST_CSS}${COLLECTION_CSS}
  #state{color:#8794b4;font-size:.85rem;margin:0 0 22px}
  body[data-state="error"] #state,body[data-state="gone"] #state{color:#f4f6fb;font-size:1rem}
</style>
</head>
<body data-state="loading">
<main data-api="${esc(api)}">
  <h1 id="title">Opening list…</h1>
  <p class="sub">Shared from The Tin</p>
  <p id="state" aria-live="polite"></p>
  <ul id="list"></ul>
  <a class="cta" href="${esc(origin)}/">Get The Tin</a>
  <p class="foot">This list is end-to-end encrypted. The key is in the part of the link after the #,
  which your browser never sends to anyone — our server only ever holds a scrambled copy, and it says
  nothing about who shared it. <a href="${esc(origin)}/">The Tin</a> is a free, open-source Pokémon
  TCG collection tracker.</p>
</main>
<noscript><p style="text-align:center">This list is decrypted in your browser, so it needs JavaScript.</p></noscript>
<script type="module" src="/assets/live-list.js?v=${ASSET_VERSIONS["live-list.js"]}"></script>
</body>
</html>`;
}

export async function onRequest(context) {
  const url = new URL(context.request.url);
  const api = context.env?.SHARE_API || DEFAULT_API;
  return new Response(renderShellHTML({ origin: url.origin, api }), {
    headers: {
      "content-type": "text/html; charset=utf-8",
      // Identical for every id, so caching it would leak nothing, but a cached shell keeps naming
      // the scripts of the deploy it came from. Always revalidated, so a new deploy's shell and
      // its stamped script URLs arrive together.
      "cache-control": "no-cache",
      "x-robots-tag": "noindex, nofollow",
      // The key sits in this page's memory. Allow it to talk to exactly one place, run exactly
      // our script, and be framed by nobody — an injected tag can't carry the fragment anywhere.
      "content-security-policy": [
        "default-src 'none'",
        "script-src 'self'",
        "style-src 'unsafe-inline'",
        `connect-src ${new URL(api).origin}`,
        // Card art from the catalog image hosts only (list-render.js builds every URL), and
        // no-referrer above, so those hosts never learn which page asked.
        `img-src 'self' ${ART_HOSTS.join(" ")}`,
        "base-uri 'none'",
        "form-action 'none'",
        "frame-ancestors 'none'",
      ].join("; "),
    },
  });
}
