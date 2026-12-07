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

/** Finite and not negative: a hand-edited link can carry anything, and "$NaN" is not a price. */
function isPrice(n) {
  return typeof n === "number" && Number.isFinite(n) && n >= 0;
}

// A condition floor reads as "what I'll accept", not as a fact about a card. Mirrors
// `CardCondition.floorLabel` in ios/.../CollectionModels.swift. DMG as a floor means "any
// condition", which isn't worth a word on the page.
const FLOOR_LABELS = { NM: "NM only", LP: "LP or better", MP: "MP or better", HP: "anything but DMG" };

/**
 * One row. Wants show priority, the most the sharer will pay and the worst condition they'll take;
 * trades show quantity, condition and the asking price. Every link version goes through here:
 * v2 only ADDED optional fields (`a`, `m`), so never branch or reject on `v`.
 */
export function renderItem(item, kind) {
  const name = esc(item.n || item.c);
  const set = item.s ? `<span class="set">${esc(item.s)}</span>` : "";
  const meta = [];
  if (kind === "trade") {
    if (item.q > 1) meta.push(`×${esc(item.q)}`);
    if (item.d) meta.push(esc(item.d));
    if (isPrice(item.a)) meta.push(`asking ${esc(money(item.a))}${item.q > 1 ? " each" : ""}`);
  } else {
    if (item.p) meta.push(`<span class="pri ${esc(item.p)}">${esc(item.p)}</span>`);
    if (Object.hasOwn(FLOOR_LABELS, item.m)) meta.push(FLOOR_LABELS[item.m]);
    if (isPrice(item.t)) meta.push(`will pay up to ${esc(money(item.t))}`);
  }
  return `<li><span class="nm">${name}</span>${set}<span class="meta">${meta.join(" · ")}</span></li>`;
}

/** The headline both pages show: "3 cards wanted" / "1 card up for trade". */
export function listTitle(payload) {
  const kind = payload.k === "trade" ? "trade" : "want";
  const count = payload.i.length;
  const noun = count === 1 ? "card" : "cards";
  return kind === "trade" ? `${count} ${noun} up for trade` : `${count} ${noun} wanted`;
}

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
