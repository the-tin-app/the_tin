// The living share page: /l/<id>#<key>. Runs in the recipient's browser.
//
// The key is in the #fragment, which browsers never send — not to Pages, not to the Worker, not in
// a Referer. So the server hands out the same empty shell for every id, this script fetches the
// ciphertext from the Worker, and the decryption happens here and only here.
//
// Wire format (mirrors ios/.../LiveShare.swift — change both or neither; see SHARING.md):
//   blob      = 0x01 || nonce(12) || AES-256-GCM ciphertext || tag(16)
//   AAD       = UTF-8 "thetin-share-v1:" + id
//   plaintext = gzip(JSON payload) — the same payload a snapshot link carries in ?d=
//
// No library: WebCrypto and DecompressionStream are in every browser we care about, and in Node.

import { renderItem, renderCollection, renderBinder, renderCardDetail, listTitle } from "./list-render.js?v=48e09285ca36";

const FORMAT_V1 = 0x01;
const ID = /^[A-Za-z0-9_-]{22}$/;
const KEY = /^[A-Za-z0-9_-]{43}$/;
/// How often an open page asks whether the list changed. A 304 costs one R2 class-B read.
export const REFRESH_MS = 60_000;

export function base64urlToBytes(s) {
  const padded = s.replaceAll("-", "+").replaceAll("_", "/");
  const binary = atob(padded + "=".repeat((4 - (padded.length % 4)) % 4));
  return Uint8Array.from(binary, (c) => c.charCodeAt(0));
}

/** `/l/<id>` + `#<key>` → `{ id, key }`, or null for anything that isn't a living link. */
export function parseLink(pathname, hash) {
  const id = pathname.replace(/^\/l\//, "").replace(/\/$/, "");
  const key = (hash || "").replace(/^#/, "");
  if (!ID.test(id) || !KEY.test(key)) return null;
  return { id, key };
}

export function aadFor(id) {
  return new TextEncoder().encode(`thetin-share-v1:${id}`);
}

/** Ciphertext blob → the list payload. Throws on a wrong key, a tampered blob, or a bad shape. */
export async function openShare(blob, key, id) {
  const bytes = new Uint8Array(blob);
  if (bytes.length < 1 + 12 + 16 || bytes[0] !== FORMAT_V1) throw new Error("unknown format");
  const cryptoKey = await crypto.subtle.importKey("raw", base64urlToBytes(key), "AES-GCM", false, ["decrypt"]);
  const plain = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: bytes.slice(1, 13), additionalData: aadFor(id) },
    cryptoKey,
    bytes.slice(13),
  );
  const stream = new Blob([plain]).stream().pipeThrough(new DecompressionStream("gzip"));
  const payload = JSON.parse(await new Response(stream).text());
  if (!payload || !Array.isArray(payload.i)) throw new Error("malformed payload");
  return payload;
}

/** The list's inner HTML. Every value goes through `esc` inside renderItem. */
export function renderLiveList(payload) {
  if (payload.k === "collection") return { title: listTitle(payload), items: renderCollection(payload) };
  if (payload.k === "binder") return { title: listTitle(payload), items: renderBinder(payload) };
  const kind = payload.k === "trade" ? "trade" : "want";
  return {
    title: listTitle(payload),
    items: payload.i.map((item) => renderItem(item, kind)).join(""),
  };
}

// ---- browser only below -------------------------------------------------------------------------

/** A failed or blocked image leaves its placeholder showing, never a broken-image icon. */
function wireArt(root) {
  root.addEventListener("error", (e) => {
    const img = e.target;
    if (img instanceof HTMLImageElement && img.parentElement?.classList.contains("art")) {
      img.parentElement.classList.add("none");
      img.remove();
    }
  }, true);   // error doesn't bubble: catch it on the way down
}

/** Tapping a card opens a larger view of it. One <dialog>, refilled per card. */
function wireCardView(list, current) {
  let dialog;
  list.addEventListener("click", (e) => {
    const button = e.target instanceof Element ? e.target.closest("button.card") : null;
    const item = button && current()?.i?.[Number(button.dataset.i)];
    if (!item) return;
    if (!dialog) {
      dialog = document.createElement("dialog");
      dialog.className = "cardview";
      document.body.append(dialog);
      wireArt(dialog);
      dialog.addEventListener("click", (ev) => {
        // The backdrop is the dialog element itself; its content is inside .detail.
        if (ev.target === dialog || (ev.target instanceof Element && ev.target.closest(".close"))) dialog.close();
      });
    }
    dialog.innerHTML = renderCardDetail(item);
    dialog.showModal();
  });
}

function show(state, text) {
  document.getElementById("state").textContent = text ?? "";
  document.body.dataset.state = state;
}

async function boot() {
  const root = document.querySelector("main");
  const api = root.dataset.api;
  const link = parseLink(location.pathname, location.hash);
  if (!link) {
    show("error", "This link is missing its key. It may have been cut short when it was pasted — ask for a fresh one.");
    return;
  }
  let etag = null;
  let shown = false;
  let current = null;
  const list = document.getElementById("list");
  wireArt(list);
  wireCardView(list, () => current);

  async function load() {
    let res;
    try {
      res = await fetch(`${api}/share/${link.id}`, {
        headers: etag ? { "if-none-match": etag } : {},
        cache: "no-store",
      });
    } catch {
      if (!shown) show("error", "Couldn't reach The Tin. Check your connection and reload.");
      return;
    }
    if (res.status === 304) return;
    if (res.status === 404) {
      document.getElementById("list").innerHTML = "";
      document.getElementById("title").textContent = "This list is no longer shared";
      document.title = "No longer shared — The Tin";
      show("gone", "Whoever shared it has stopped sharing it, or it expired. Ask them for a new link.");
      return;
    }
    if (!res.ok) { if (!shown) show("error", "Something went wrong loading this list. Try again shortly."); return; }
    try {
      const payload = await openShare(await res.arrayBuffer(), link.key, link.id);
      const { title, items } = renderLiveList(payload);
      document.getElementById("title").textContent = title;
      document.title = `${title} — The Tin`;
      document.body.dataset.kind = ["collection", "binder"].includes(payload.k) ? "collection" : "list";
      current = payload;
      list.innerHTML = items;
      etag = res.headers.get("etag");
      shown = true;
      show("ok", payload.k === "collection"
        ? "Live and view-only: this page updates when their tin changes."
        : payload.k === "binder"
        ? "Open this link on an iPhone with The Tin to add the binder to your own. This page updates when theirs changes."
        : "Live: this page updates when the list changes.");
    } catch {
      show("error", "This link's key doesn't open this list. It may have been cut short when it was pasted.");
    }
  }

  await load();
  setInterval(() => { if (document.visibilityState === "visible") load(); }, REFRESH_MS);
  document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") load(); });
}

if (typeof document !== "undefined" && document.querySelector("main[data-api]")) boot();
