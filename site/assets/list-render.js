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

/** One row. Wants show a target price; trades show quantity and condition; a collection shows
 *  quantity, condition and grade — and never a price (see renderCollection). */
export function renderItem(item, kind) {
  const name = esc(item.n || item.c);
  const set = item.s ? `<span class="set">${esc(item.s)}</span>` : "";
  const meta = [];
  if (kind === "collection") {
    if (item.q > 1) meta.push(`×${esc(item.q)}`);
    if (item.g) meta.push(esc(item.g));
    else if (item.d) meta.push(esc(String(item.d).toUpperCase()));
  } else if (kind === "trade") {
    if (item.q > 1) meta.push(`×${esc(item.q)}`);
    if (item.d) meta.push(esc(item.d));
  } else {
    if (item.p) meta.push(`<span class="pri ${esc(item.p)}">${esc(item.p)}</span>`);
    if (typeof item.t === "number") meta.push(`target ${esc(money(item.t))}`);
  }
  return `<li><span class="nm">${name}</span>${set}<span class="meta">${meta.join(" · ")}</span></li>`;
}

/** The headline both pages show: "3 cards wanted" / "1 card up for trade" / "A tin of 40 cards". */
export function listTitle(payload) {
  if (payload.k === "collection") {
    const copies = payload.i.reduce((n, it) => n + (Number.isInteger(it.q) && it.q > 0 ? it.q : 1), 0);
    return `A tin of ${copies} ${copies === 1 ? "card" : "cards"}`;
  }
  const kind = payload.k === "trade" ? "trade" : "want";
  const count = payload.i.length;
  const noun = count === 1 ? "card" : "cards";
  return kind === "trade" ? `${count} ${noun} up for trade` : `${count} ${noun} wanted`;
}

/** A whole collection (the read-only web viewer): rows under their divider's name, in the order
 *  the app sent them. Carries no prices by design — what someone owns is shareable, what it is
 *  worth is not something a link should broadcast. */
export function renderCollection(payload) {
  let out = "";
  let divider;
  for (const item of payload.i) {
    const name = item.b || "No divider";
    if (name !== divider) {
      divider = name;
      out += `<li class="div">${esc(name)}</li>`;
    }
    out += renderItem(item, "collection");
  }
  return out;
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
  li.div{display:block;border-bottom:none;padding:20px 0 4px;color:#f4c542;font-weight:600;
         font-size:.8rem;letter-spacing:.06em;text-transform:uppercase}
  .cta{display:inline-block;background:#f4c542;color:#12213f;font-weight:600;
       text-decoration:none;padding:12px 20px;border-radius:10px}
  .foot{margin-top:18px;font-size:.8rem;color:#8794b4;line-height:1.5}
  .foot a{color:#aeb9d4}
`;
