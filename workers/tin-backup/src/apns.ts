/// Apple Push Notification service client, just enough to send ONE kind of message: a silent
/// background push ("a new catalog is out, wake up and check your price alerts"). See ALERTS.md.
///
/// The push carries no card, no price and no user data: `{"aps":{"content-available":1},"v":N}`.
/// The phone fetches the catalog delta itself and decides locally whether any wishlist target was
/// hit, so the server never learns what anyone is watching.

export interface ApnsEnv {
  /// The .p8 auth key (PEM text). A Worker SECRET — never a var, never in git.
  APNS_KEY_P8?: string;
  /// 10-character Key ID shown next to the key in the Apple Developer portal.
  APNS_KEY_ID?: string;
  /// 10-character Team ID.
  APNS_TEAM_ID?: string;
  /// The app's bundle id, which APNs requires as the topic. Defaults to the shipping app.
  APNS_TOPIC?: string;
}

export type ApnsHost = "production" | "sandbox";
/// ok: delivered to APNs. gone: the token is dead, drop it. retry: APNs or the network hiccuped,
/// leave the token alone. auth: OUR credentials were refused — stop the whole run, prune nothing.
export type ApnsOutcome = "ok" | "gone" | "retry" | "auth";

const HOSTS: Record<ApnsHost, string> = {
  production: "https://api.push.apple.com",
  sandbox: "https://api.sandbox.push.apple.com",
};
const DEFAULT_TOPIC = "ai.reyes.thetin";
/// APNs rejects provider tokens older than 60 minutes and ones minted more than once per 20.
const JWT_REFRESH_MS = 40 * 60 * 1000;

const b64url = (bytes: ArrayBuffer | Uint8Array | string): string => {
  const u8 = typeof bytes === "string" ? new TextEncoder().encode(bytes) : new Uint8Array(bytes);
  let s = "";
  for (const b of u8) s += String.fromCharCode(b);
  return btoa(s).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
};

function pemToDer(pem: string): Uint8Array {
  const body = pem.replace(/-----(BEGIN|END) PRIVATE KEY-----/g, "").replace(/\s+/g, "");
  return Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
}

/// ES256 JWS for APNs token auth. WebCrypto's ECDSA signature is already the raw r||s form a JWS
/// wants (not DER), so it is used as-is.
export async function makeProviderToken(env: ApnsEnv, nowSeconds: number): Promise<string> {
  if (!env.APNS_KEY_P8 || !env.APNS_KEY_ID || !env.APNS_TEAM_ID) throw new Error("apns_not_configured");
  const key = await crypto.subtle.importKey(
    "pkcs8", pemToDer(env.APNS_KEY_P8), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"],
  );
  const signingInput = `${b64url(JSON.stringify({ alg: "ES256", kid: env.APNS_KEY_ID }))}.${b64url(JSON.stringify({ iss: env.APNS_TEAM_ID, iat: nowSeconds }))}`;
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(signingInput));
  return `${signingInput}.${b64url(sig)}`;
}

let cached: { token: string; mintedAt: number; fingerprint: string } | null = null;

export async function providerToken(env: ApnsEnv, now = Date.now()): Promise<string> {
  const fingerprint = `${env.APNS_KEY_ID}|${env.APNS_TEAM_ID}`;
  if (cached && cached.fingerprint === fingerprint && now - cached.mintedAt < JWT_REFRESH_MS) return cached.token;
  const token = await makeProviderToken(env, Math.floor(now / 1000));
  cached = { token, mintedAt: now, fingerprint };
  return token;
}

export function resetProviderTokenCache(): void { cached = null; }

/// Send one silent push. `fetchImpl` is injectable so tests never touch the network.
export async function sendSilentPush(
  env: ApnsEnv,
  deviceToken: string,
  host: ApnsHost,
  catalogVersion: number,
  fetchImpl: typeof fetch = fetch,
): Promise<ApnsOutcome> {
  const jwt = await providerToken(env);
  let res: Response;
  try {
    res = await fetchImpl(`${HOSTS[host]}/3/device/${deviceToken}`, {
      method: "POST",
      headers: {
        authorization: `bearer ${jwt}`,
        "apns-topic": env.APNS_TOPIC ?? DEFAULT_TOPIC,
        // background pushes must be priority 5 or APNs rejects them
        "apns-push-type": "background",
        "apns-priority": "5",
        "content-type": "application/json",
      },
      body: JSON.stringify({ aps: { "content-available": 1 }, v: catalogVersion }),
    });
  } catch {
    return "retry";
  }
  if (res.status === 200) return "ok";
  if (res.status === 410) return "gone"; // Unregistered: app deleted or token rotated
  if (res.status === 429 || res.status >= 500) return "retry";
  let reason = "";
  try { reason = ((await res.json()) as { reason?: string }).reason ?? ""; } catch { /* no body */ }
  if (res.status === 400 && (reason === "BadDeviceToken" || reason === "DeviceTokenNotForTopic")) return "gone";
  // 403 Invalid/ExpiredProviderToken, 400 MissingTopic, TopicDisallowed: the fault is ours.
  if (res.status === 403 || res.status === 400) {
    if (reason === "ExpiredProviderToken") resetProviderTokenCache();
    return "auth";
  }
  return "retry";
}
