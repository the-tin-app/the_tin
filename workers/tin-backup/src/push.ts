import type { Env } from "./index";
import { sendSilentPush, type ApnsHost, type ApnsOutcome } from "./apns";

/// Push price alerts, server half. See ALERTS.md for the whole design.
///
/// ## What this endpoint holds, and what it never sees
///
/// One APNs device token per opted-in install, tagged production or sandbox. That is all. The
/// wishlist and its target prices stay on the phone: after the nightly catalog publish the server
/// sends a content-free silent push, and the PHONE downloads the catalog delta and compares it to
/// its own targets. Nothing here can say what anyone is watching.
///
/// ## Routes
///
/// - `PUT    /push/register`  App Check + `{token, env}`. Idempotent; each call renews the entry.
/// - `DELETE /push/register`  `{token}`. No App Check, so opting out works when attestation is down.
/// - `POST   /push/fanout`    `Authorization: Bearer <PUSH_TRIGGER_SECRET>` + `{version, cursor?}`.
///   Called by the nightly pipeline after it publishes. Sends one bounded page of pushes and
///   returns `{sent, pruned, retried, next}`; the caller repeats with `cursor: next` until it is
///   null. Paged, not queued: a page stays under the Worker's subrequest limit, and it needs no
///   Queue to be created.

const TOKEN = /^[0-9a-fA-F]{64,200}$/;
const KEY_PREFIX = "t/";
/// An entry the app has not renewed in this long is dropped (app launch re-registers, so a live
/// install never reaches it). Keeps the table from filling with phones that are in a drawer.
const ENTRY_TTL_SECONDS = 180 * 24 * 60 * 60;
/// Tokens per fanout call. Each costs one APNs request plus at most one KV delete, and a Worker
/// invocation on the free plan is capped at 50 subrequests — so the default leaves headroom.
/// Raise it with PUSH_BATCH on the paid plan (limit 1000).
export const DEFAULT_BATCH = 40;
const MAX_BODY = 1024;

export interface PushEnv {
  /// KV namespace holding `t/<sha256(token)>` → `{token, env, at}`. Create once; see ALERTS.md.
  PUSH_TOKENS?: KVNamespace;
  /// Shared secret the nightly pipeline presents to /push/fanout. A Worker SECRET.
  PUSH_TRIGGER_SECRET?: string;
  PUSH_BATCH?: string;
  /// Registrations per client IP per minute. Absent binding fails open (tests, `wrangler dev`).
  PUSH_REGISTER_IP_LIMITER?: RateLimit;
}

interface Entry { token: string; env: ApnsHost; at: string }

function json(status: number, body: unknown, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store", "x-robots-tag": "noindex", ...headers },
  });
}

async function sha256Hex(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/// Compare digests, not the secrets, so neither length nor an early mismatch is observable.
async function secretMatches(given: string, expected: string): Promise<boolean> {
  const [a, b] = await Promise.all([sha256Hex(given), sha256Hex(expected)]);
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

async function readJson(req: Request): Promise<Record<string, unknown> | null> {
  const text = await req.text();
  if (text.length > MAX_BODY) return null;
  try {
    const v = JSON.parse(text);
    return v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null;
  } catch { return null; }
}

const entryKey = async (token: string) => `${KEY_PREFIX}${await sha256Hex(token)}`;

export async function handlePush(
  req: Request,
  env: Env,
  verify: (token: string, env: Env) => Promise<boolean>,
  send: (env: Env, token: string, host: ApnsHost, version: number) => Promise<ApnsOutcome> =
    (e, t, h, v) => sendSilentPush(e, t, h, v),
): Promise<Response> {
  const path = new URL(req.url).pathname;
  // Not configured (no KV namespace yet): say so plainly instead of a 500, so merging this
  // before the resources exist cannot break anything else.
  if (!env.PUSH_TOKENS) return json(503, { error: "push_not_configured" });

  if (path === "/push/register" && (req.method === "PUT" || req.method === "DELETE")) {
    if (req.method === "PUT") {
      if (env.PUSH_REGISTER_IP_LIMITER) {
        const ip = req.headers.get("CF-Connecting-IP") ?? "unknown";
        if (!(await env.PUSH_REGISTER_IP_LIMITER.limit({ key: ip })).success)
          return json(429, { error: "rate_limited" }, { "retry-after": "60" });
      }
      const appCheck = req.headers.get("X-Firebase-AppCheck");
      if (!appCheck || !(await verify(appCheck, env))) return json(401, { error: "unauthenticated" });
    }
    const body = await readJson(req);
    const token = typeof body?.token === "string" ? body.token.toLowerCase() : "";
    if (!TOKEN.test(token)) return json(400, { error: "bad_token" });
    const key = await entryKey(token);
    if (req.method === "DELETE") {
      await env.PUSH_TOKENS.delete(key); // idempotent
      return new Response(null, { status: 204 });
    }
    const host = body?.env;
    if (host !== "production" && host !== "sandbox") return json(400, { error: "bad_env" });
    const entry: Entry = { token, env: host, at: new Date().toISOString() };
    await env.PUSH_TOKENS.put(key, JSON.stringify(entry), { expirationTtl: ENTRY_TTL_SECONDS });
    return new Response(null, { status: 204 });
  }

  if (path === "/push/fanout" && req.method === "POST") {
    const auth = req.headers.get("authorization") ?? "";
    // No secret configured must mean closed, never open.
    if (!env.PUSH_TRIGGER_SECRET || !auth.startsWith("Bearer ") ||
        !(await secretMatches(auth.slice(7), env.PUSH_TRIGGER_SECRET))) {
      return json(401, { error: "unauthenticated" });
    }
    const body = await readJson(req);
    const version = body?.version;
    if (typeof version !== "number" || !Number.isInteger(version) || version < 1) return json(400, { error: "bad_version" });
    const cursor = typeof body?.cursor === "string" && body.cursor ? body.cursor : undefined;
    const limit = Math.max(1, Math.min(Number(env.PUSH_BATCH) || DEFAULT_BATCH, 500));

    const page = await env.PUSH_TOKENS.list({ prefix: KEY_PREFIX, limit, cursor });
    type Result = { key: string; outcome: ApnsOutcome; host?: ApnsHost; threw?: boolean };
    const results: Result[] = await Promise.all(page.keys.map(async (k): Promise<Result> => {
      const raw = await env.PUSH_TOKENS!.get(k.name);
      if (!raw) return { key: k.name, outcome: "gone" };
      let entry: Entry;
      try { entry = JSON.parse(raw) as Entry; } catch { return { key: k.name, outcome: "gone" }; }
      try { return { key: k.name, outcome: await send(env, entry.token, entry.env, version), host: entry.env }; }
      catch { return { key: k.name, outcome: "auth", host: entry.env, threw: true }; }
    }));

    // Our own credentials were refused for the App Store and TestFlight (production), or the key
    // isn't configured at all: every token would fail the same way. Stop the run, delete nothing,
    // and let the pipeline's notify() surface it.
    //
    // A refusal for a SANDBOX token alone is different. Only builds run from Xcode register
    // sandbox tokens, and a Production-only key (what Apple offers once a team has used its
    // team-scoped keys) is refused there with 403. That must not stop alerts for everyone else, so
    // those are skipped: kept, not sent, counted. If the key does cover sandbox, they just send.
    if (results.some((r) => r.outcome === "auth" && (r.threw || r.host !== "sandbox"))) {
      return json(502, { error: "apns_auth" });
    }

    const gone = results.filter((r) => r.outcome === "gone");
    await Promise.all(gone.map((r) => env.PUSH_TOKENS!.delete(r.key)));
    return json(200, {
      sent: results.filter((r) => r.outcome === "ok").length,
      pruned: gone.length,
      retried: results.filter((r) => r.outcome === "retry").length,
      skipped: results.filter((r) => r.outcome === "auth").length,
      next: page.list_complete ? null : page.cursor,
    });
  }

  if (path === "/push/register" || path === "/push/fanout") return json(405, { error: "method_not_allowed" });
  return json(404, { error: "not_found" });
}
