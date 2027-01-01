// Shared by the server-rendered snapshot page (functions/l.js) and the browser-rendered living
// page (assets/live-list.js), so a want or trade row looks the same whichever link it came from.
// Pure string building, no DOM and no Node APIs: it runs in a Pages Function and in the browser.

export function esc(s) {
  return String(s ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

export function money(n) {
  return `$${Number(n).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
}

/** One row. Wants show a target price; trades show quantity and condition or grade; a deck shows how many
 *  copies it runs and which print; a collection shows quantity, condition and grade — and never a
 *  price (see renderCollection). */
export function renderItem(item, kind) {
  const name = esc(item.n || item.c);
  if (kind === "deck") {
    const print = setLine(item);
    return `<li><span class="nm">${qtyOf(item)} ${name}</span>${print ? `<span class="set">${print}</span>` : ""}</li>`;
  }
  const set = item.s ? `<span class="set">${esc(item.s)}</span>` : "";
  const meta = [];
  if (kind === "collection") {
    if (item.q > 1) meta.push(`×${esc(item.q)}`);
    if (item.g) meta.push(esc(item.g));
    else if (item.d) meta.push(esc(String(item.d).toUpperCase()));
  } else if (kind === "trade") {
    if (item.q > 1) meta.push(`×${esc(item.q)}`);
    if (item.g) meta.push(esc(item.g));
    else if (item.d) meta.push(esc(item.d));
  } else {
    if (item.p) meta.push(`<span class="pri ${esc(item.p)}">${esc(item.p)}</span>`);
    if (typeof item.t === "number") meta.push(`target ${esc(money(item.t))}`);
  }
  return `<li><span class="nm">${name}</span>${set}<span class="meta">${meta.join(" · ")}</span></li>`;
}

/** The headline both pages show: "3 cards wanted" / "1 card up for trade" / "A tin of 40 cards" /
 *  a deck's own name. */
export function listTitle(payload) {
  if (payload.k === "deck") {
    const name = typeof payload.t === "string" ? payload.t.trim().slice(0, 60) : "";
    return name || "A deck list";
  }
  if (payload.k === "collection") {
    const copies = payload.i.reduce((n, it) => n + (Number.isInteger(it.q) && it.q > 0 ? it.q : 1), 0);
    return `A tin of ${copies} ${copies === 1 ? "card" : "cards"}`;
  }
  if (payload.k === "binder") {
    const name = typeof payload.b?.n === "string" ? payload.b.n.trim().slice(0, 60) : "";
    return name || "A shared binder";
  }
  const kind = payload.k === "trade" ? "trade" : "want";
  const count = payload.i.length;
  const noun = count === 1 ? "card" : "cards";
  return kind === "trade" ? `${count} ${noun} up for trade` : `${count} ${noun} wanted`;
}

// ---- the whole tin (kind "collection") ----------------------------------------------------------

/** The only hosts card art may come from: the catalog art the app itself shows (TCGdex), and the
 *  TCGplayer CDN for cards TCGdex has no art for. Never the owner's own photos. The page's CSP
 *  `img-src` lists exactly these, so a crafted payload can't point an image anywhere else either. */
export const ART_HOSTS = ["https://assets.tcgdex.net", "https://tcgplayer-cdn.tcgplayer.com"];

// `a`: a TCGdex asset path, "en/swsh/swsh7/215": language, series, set, card. Built into a URL
// here, never taken whole from the payload, and anything that doesn't match is simply no art.
const ART_PATH = /^[a-z]{2}(?:-[a-z]{2,4})?\/[a-z0-9-]{1,24}\/[a-z0-9.-]{1,32}\/[A-Za-z0-9._!%-]{1,32}$/;

/** Card art for one item, or null. `size` "small" for the grid, "large" for the tapped view. */
export function artURL(item, size = "small") {
  const a = item?.a;
  if (typeof a === "string" && ART_PATH.test(a) && !a.split("/").some((seg) => seg === "." || seg === "..")) {
    return `${ART_HOSTS[0]}/${a}/${size === "large" ? "high" : "low"}.webp`;
  }
  const x = item?.x;
  if (Number.isInteger(x) && x > 0 && x < 1e10) {
    return `${ART_HOSTS[1]}/product/${x}_${size === "large" ? "in_800x800" : "200w"}.jpg`;
  }
  return null;
}

export const qtyOf = (item) => (Number.isInteger(item.q) && item.q > 0 ? item.q : 1);

/** "Evolving Skies · #215". Older payloads have no number: just the set. */
function setLine(item) {
  const parts = [];
  if (item.s) parts.push(esc(item.s));
  if (item.u) parts.push(`#${esc(item.u)}`);
  return parts.join(" · ");
}

/** Printing, then grade or condition: "Reverse Holo", "PSA 10" / "NM". */
function tags(item) {
  const out = [];
  if (item.v) out.push(`<span class="tag">${esc(item.v)}</span>`);
  if (item.g) out.push(`<span class="tag grade">${esc(item.g)}</span>`);
  else if (item.d) out.push(`<span class="tag">${esc(String(item.d).toUpperCase())}</span>`);
  return out.join("");
}

/** The art box: the image over a placeholder that shows when there is no art or it fails. */
function artBox(item, size) {
  const src = artURL(item, size);
  const label = esc(item.n || item.c);
  const img = src
    ? `<img src="${esc(src)}" alt="" loading="${size === "large" ? "eager" : "lazy"}" decoding="async" referrerpolicy="no-referrer">`
    : "";
  return `<span class="art${src ? "" : " none"}"><span class="ph">${label}</span>${img}</span>`;
}

/** One card in the grid. `index` points back into payload.i for the larger view. */
export function renderTile(item, index) {
  const name = esc(item.n || item.c);
  const q = qtyOf(item);
  return `<li class="tile"><button type="button" class="card" data-i="${index}">` +
    artBox(item, "small") +
    (q > 1 ? `<span class="qty" aria-label="${q} copies">×${q}</span>` : "") +
    `<span class="nm">${name}</span>` +
    `<span class="setl">${setLine(item)}</span>` +
    `<span class="tags">${tags(item)}</span>` +
    `</button></li>`;
}

/** A whole collection (the read-only web viewer): a grid of cards under each divider's name, in
 *  the order the app sent them. Carries no prices by design — what someone owns is shareable,
 *  what it is worth is not something a link should broadcast. */
export function renderCollection(payload) {
  // One section per divider, in the order dividers first appear. The app already sends them
  // divider by divider; merging by name keeps one heading per divider even if a payload doesn't.
  const groups = [];
  const byName = new Map();
  payload.i.forEach((item, index) => {
    const name = item.b || "No divider";
    let g = byName.get(name);
    if (!g) { byName.set(name, (g = { name, copies: 0, tiles: [] })); groups.push(g); }
    g.copies += qtyOf(item);
    g.tiles.push(renderTile(item, index));
  });
  return groups.map((g) =>
    `<li class="group"><h2 class="div">${esc(g.name)} <span class="cnt">${g.copies} ${g.copies === 1 ? "card" : "cards"}</span></h2>` +
    `<ul class="tiles">${g.tiles.join("")}</ul></li>`).join("");
}

// ---- a digital binder (kind "binder") -----------------------------------------------------------

const MAX_POCKETS = 5000;   // PocketPlan.maxPockets in the app
const side = (n) => (Number.isInteger(n) ? Math.min(Math.max(n, 2), 5) : 3);   // BinderShape.range

/** A binder's pages, pocket by pocket. It says which card goes where, never whether the sender has
 *  it. Page size and positions come from the payload, so they are clamped the way the app does;
 *  pages with nothing planned are skipped. */
export function renderBinder(payload) {
  const rows = side(payload.b?.r), cols = side(payload.b?.c), per = rows * cols;
  const pages = new Map();
  payload.i.forEach((item, index) => {
    const o = item?.o;
    if (!Number.isInteger(o) || o < 0 || o >= MAX_POCKETS) return;
    const p = Math.floor(o / per);
    if (!pages.has(p)) pages.set(p, new Array(per).fill(null));
    pages.get(p)[o % per] ??= renderTile({ ...item, q: 1 }, index);
  });
  return [...pages.keys()].sort((a, b) => a - b).map((p) =>
    `<li class="group"><h2 class="div">Page ${p + 1}</h2><ul class="tiles pocket" style="--cols:${cols}">` +
    pages.get(p).map((tile) => tile ?? `<li class="tile"><span class="art none empty"></span></li>`).join("") +
    `</ul></li>`).join("");
}

/** The larger view of one card, shown when a tile is tapped. */
export function renderCardDetail(item) {
  const q = qtyOf(item);
  const facts = [];
  if (item.s) facts.push(["Set", esc(item.s)]);
  if (item.u) facts.push(["Number", `#${esc(item.u)}`]);
  if (item.v) facts.push(["Printing", esc(item.v)]);
  if (item.g) facts.push(["Grade", esc(item.g)]);
  else if (item.d) facts.push(["Condition", esc(String(item.d).toUpperCase())]);
  // A binder's pocket (`o`) is a place for a card, not a count of copies.
  if (!Number.isInteger(item.o)) facts.push(["Copies", String(q)]);
  if (item.b) facts.push(["Divider", esc(item.b)]);
  return `<div class="detail">${artBox(item, "large")}` +
    `<div class="info"><h3>${esc(item.n || item.c)}</h3><dl>` +
    facts.map(([k, v]) => `<dt>${k}</dt><dd>${v}</dd>`).join("") +
    `</dl><button type="button" class="close">Close</button></div></div>`;
}

export const COLLECTION_CSS = `
  body[data-kind="collection"] main{max-width:1120px}
  #list .group{display:block;border:none;padding:0;margin:0 0 8px}
  h2.div{margin:22px 0 10px;color:#f4c542;font-weight:600;font-size:.8rem;letter-spacing:.06em;
         text-transform:uppercase;display:flex;gap:8px;align-items:baseline}
  h2.div .cnt{color:#8794b4;font-weight:500;letter-spacing:0;text-transform:none}
  ul.tiles{list-style:none;padding:0;margin:0;display:grid;gap:12px;
           grid-template-columns:repeat(auto-fill,minmax(104px,1fr))}
  @media (min-width:700px){ul.tiles{grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:16px}}
  li.tile{display:block;border:none;padding:0}
  ul.tiles.pocket{grid-template-columns:repeat(var(--cols),minmax(0,1fr));gap:10px;max-width:620px}
  .art.empty{background:none;box-shadow:none;border:1px dashed rgba(174,185,212,.3)}
  button.card{all:unset;box-sizing:border-box;display:flex;flex-direction:column;gap:3px;width:100%;
              cursor:pointer;position:relative;border-radius:10px}
  button.card:focus-visible{outline:2px solid #f4c542;outline-offset:3px}
  .art{position:relative;display:block;width:100%;aspect-ratio:63/88;border-radius:6%/4.3%;overflow:hidden;
       background:linear-gradient(160deg,#1d3260,#16274a);box-shadow:0 1px 3px rgba(0,0,0,.35)}
  .art img{position:absolute;inset:0;width:100%;height:100%;object-fit:cover;display:block}
  .art .ph{position:absolute;inset:0;display:flex;align-items:center;justify-content:center;text-align:center;
           padding:10px;font-size:.75rem;color:#aeb9d4;line-height:1.3;word-break:break-word}
  .art.none .ph::before{content:"";position:absolute;inset:8%;border:1px dashed rgba(174,185,212,.25);border-radius:5%}
  .qty{position:absolute;top:6px;right:6px;background:#f4c542;color:#12213f;font-weight:700;font-size:.72rem;
       padding:2px 6px;border-radius:999px}
  button.card .nm{font-weight:600;font-size:.82rem;margin-top:4px;line-height:1.25;
                  overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
  .setl{color:#aeb9d4;font-size:.72rem;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
  .tags{display:flex;flex-wrap:wrap;gap:4px}
  .tag{font-size:.66rem;color:#d8deec;background:rgba(255,255,255,.08);padding:1px 6px;border-radius:5px}
  .tag.grade{background:rgba(244,197,66,.16);color:#f4c542}
  dialog.cardview{border:none;padding:0;background:#16274a;color:#f4f6fb;border-radius:16px;
                  width:min(92vw,720px);max-height:92vh;overflow:auto}
  dialog.cardview::backdrop{background:rgba(5,10,25,.72)}
  .detail{display:flex;gap:20px;padding:20px;flex-wrap:wrap}
  .detail .art{width:min(100%,300px);margin:0 auto}
  .detail .info{flex:1;min-width:200px}
  .detail h3{margin:0 0 12px;font-size:1.25rem}
  .detail dl{display:grid;grid-template-columns:auto 1fr;gap:6px 14px;margin:0 0 18px;font-size:.9rem}
  .detail dt{color:#8794b4}
  .detail dd{margin:0}
  .detail .close{all:unset;cursor:pointer;background:#f4c542;color:#12213f;font-weight:600;
                 padding:10px 18px;border-radius:10px}
`;

export const LIST_CSS = `
  body{margin:0;font-family:-apple-system,system-ui,sans-serif;background:#12213f;color:#f4f6fb;
       min-height:100vh;padding:32px 20px;display:flex;justify-content:center}
  main{width:100%;max-width:520px}
  h1{font-size:1.5rem;margin:0 0 2px}
  .sub{color:#8794b4;font-size:.85rem;margin:0 0 22px}
  ul{list-style:none;padding:0;margin:0 0 24px}
  li{display:flex;align-items:baseline;gap:8px;flex-wrap:wrap;
     padding:10px 0;border-bottom:1px solid rgba(255,255,255,.08)}
  .nm{font-weight:600}
  .set{color:#aeb9d4;font-size:.85rem}
  .meta{margin-left:auto;color:#aeb9d4;font-size:.85rem;font-variant-numeric:tabular-nums}
  .pri.high{color:#ff8a80;font-weight:600}
  .pri.grail{color:#ffd54f;font-weight:600}
  .pri.low{color:#8794b4}
  .cta{display:inline-block;background:#f4c542;color:#12213f;font-weight:600;
       text-decoration:none;padding:12px 20px;border-radius:10px}
  .foot{margin-top:18px;font-size:.8rem;color:#8794b4;line-height:1.5}
  .foot a{color:#aeb9d4}
`;
