// Push for a fax queued for a machine (docs/plans/2026-12-14-push.md): APNs
// for iOS, FCM for Android. Nothing here throws: a push that fails is logged
// by ID and status, and sending a fax is unaffected. Credentials are Workers
// secrets; a platform without them is skipped.
import { type Env, log } from "./store";

const APNS_TOPIC = "com.artifact.facsimile";
const APNS_SANDBOX = "https://api.sandbox.push.apple.com";
const APNS_PRODUCTION = "https://api.push.apple.com";
const FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging";
const GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token";
// Apple wants a provider token refreshed no more often than every 20 minutes
// and at least hourly.
const APNS_JWT_MS = 50 * 60 * 1000;
// An access token is asked for a little short of its lifetime.
const FCM_SKEW_MS = 60 * 1000;

const encoder = new TextEncoder();

function b64url(bytes: ArrayBuffer | Uint8Array | string): string {
  const view = typeof bytes === "string" ? encoder.encode(bytes) : new Uint8Array(bytes);
  let s = "";
  for (const b of view) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

// A PKCS#8 PEM as DER. A secrets store sometimes flattens the newlines to a
// literal `\n`.
function pemBytes(pem: string): Uint8Array {
  const body = pem
    .replace(/\\n/g, "\n")
    .replace(/-----[A-Z ]+-----/g, "")
    .replace(/\s+/g, "");
  return Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
}

async function signJwt(
  key: CryptoKey,
  algorithm: string | { name: string; hash: string },
  header: Record<string, unknown>,
  claims: Record<string, unknown>,
): Promise<string> {
  const input = `${b64url(JSON.stringify(header))}.${b64url(JSON.stringify(claims))}`;
  // ECDSA signs to the raw r||s form that JOSE wants.
  return `${input}.${b64url(await crypto.subtle.sign(algorithm, key, encoder.encode(input)))}`;
}

// ---------------------------------------------------------------- APNs

const apnsJwts = new Map<string, { jwt: string; at: number }>();

async function apnsJwt(keyP8: string, keyId: string, teamId: string, now: number): Promise<string> {
  const cacheKey = `${keyId}:${teamId}`;
  const cached = apnsJwts.get(cacheKey);
  if (cached && now - cached.at < APNS_JWT_MS) return cached.jwt;
  const key = await crypto.subtle.importKey("pkcs8", pemBytes(keyP8), { name: "ECDSA", namedCurve: "P-256" }, false, [
    "sign",
  ]);
  const jwt = await signJwt(
    key,
    { name: "ECDSA", hash: "SHA-256" },
    { alg: "ES256", kid: keyId },
    { iss: teamId, iat: Math.floor(now / 1000) },
  );
  apnsJwts.set(cacheKey, { jwt, at: now });
  return jwt;
}

interface Target {
  machine: string;
  platform: string;
  token: string;
  environment: string | null;
}

export interface FaxPush {
  // The fax the push is for; the alert's collapse ID.
  fax: string;
  // The fax's reference, `FX-000025`. It rides in the alert as a custom `ref`
  // key so the app can remove the alert once the fax prints.
  ref: string;
  // The sender's handle, as `FROM ~HANDLE` in the alert. Null reads `NEW FAX`.
  from: string | null;
}

async function dropToken(env: Env, t: Target, platform: string): Promise<void> {
  await env.DB.prepare("DELETE FROM push_tokens WHERE machine = ? AND token = ?").bind(t.machine, t.token).run();
  log("push-token-dead", { machine: t.machine, platform });
}

// One iOS install gets two pushes: the alert, and the background push that
// wakes the app to print. Returns whether the token is dead.
async function sendApns(t: Target, push: FaxPush, jwt: string, doFetch: typeof fetch): Promise<{ dead: boolean }> {
  const host = t.environment === "sandbox" ? APNS_SANDBOX : APNS_PRODUCTION;
  const url = `${host}/3/device/${t.token}`;
  const common = { authorization: `bearer ${jwt}`, "apns-topic": APNS_TOPIC, "content-type": "application/json" };
  const alert = doFetch(url, {
    method: "POST",
    headers: { ...common, "apns-push-type": "alert", "apns-priority": "10", "apns-collapse-id": push.fax },
    body: JSON.stringify({
      aps: {
        alert: { title: "INCOMING FAX", body: push.from ? `FROM ~${push.from}` : "NEW FAX" },
        // The fax line's receive sound at a quarter level (tools/fax-line/bake.mjs);
        // an install without the file plays the default sound.
        sound: "fax_notify.wav",
        "thread-id": "faxes",
      },
      ref: push.ref,
    }),
  });
  const background = doFetch(url, {
    method: "POST",
    headers: { ...common, "apns-push-type": "background", "apns-priority": "5" },
    body: JSON.stringify({ aps: { "content-available": 1 } }),
  });
  let dead = false;
  const kinds = ["alert", "background"];
  const results = await Promise.allSettled([alert, background]);
  for (const [i, r] of results.entries()) {
    if (r.status === "rejected") {
      log("push-failed", { machine: t.machine, platform: "ios", kind: kinds[i], error: "network" });
      continue;
    }
    const status = r.value.status;
    if (status === 200) {
      log("push-sent", { machine: t.machine, platform: "ios", kind: kinds[i], status });
      continue;
    }
    const reason = await r.value
      .json<{ reason?: string }>()
      .then((b) => b.reason)
      .catch(() => undefined);
    if (status === 410 || (status === 400 && reason === "BadDeviceToken")) dead = true;
    log("push-failed", { machine: t.machine, platform: "ios", kind: kinds[i], status, reason });
  }
  return { dead };
}

// ---------------------------------------------------------------- FCM

interface ServiceAccount {
  client_email: string;
  private_key: string;
  project_id: string;
}

function serviceAccount(json: string): ServiceAccount | null {
  try {
    const v = JSON.parse(json) as Partial<ServiceAccount>;
    if (typeof v.client_email === "string" && typeof v.private_key === "string" && typeof v.project_id === "string") {
      return { client_email: v.client_email, private_key: v.private_key, project_id: v.project_id };
    }
  } catch {}
  return null;
}

const fcmTokens = new Map<string, { token: string; expires: number }>();

async function fcmAccessToken(sa: ServiceAccount, now: number, doFetch: typeof fetch): Promise<string | null> {
  const cached = fcmTokens.get(sa.client_email);
  if (cached && now < cached.expires) return cached.token;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemBytes(sa.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const iat = Math.floor(now / 1000);
  const assertion = await signJwt(
    key,
    "RSASSA-PKCS1-v1_5",
    { alg: "RS256", typ: "JWT" },
    { iss: sa.client_email, scope: FCM_SCOPE, aud: GOOGLE_TOKEN_URL, iat, exp: iat + 3600 },
  );
  const r = await doFetch(GOOGLE_TOKEN_URL, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion }),
  });
  if (!r.ok) {
    log("push-failed", { platform: "android", step: "token", status: r.status });
    return null;
  }
  const b = await r.json<{ access_token?: string; expires_in?: number }>();
  if (!b.access_token) return null;
  fcmTokens.set(sa.client_email, {
    token: b.access_token,
    expires: now + (b.expires_in ?? 3600) * 1000 - FCM_SKEW_MS,
  });
  return b.access_token;
}

async function sendFcm(
  t: Target,
  sa: ServiceAccount,
  accessToken: string,
  doFetch: typeof fetch,
): Promise<{ dead: boolean; unauthorized: boolean }> {
  const r = await doFetch(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
    method: "POST",
    headers: { authorization: `Bearer ${accessToken}`, "content-type": "application/json" },
    body: JSON.stringify({ message: { token: t.token, android: { priority: "HIGH" }, data: { kind: "fax" } } }),
  });
  if (r.ok) {
    log("push-sent", { machine: t.machine, platform: "android", kind: "data", status: r.status });
    return { dead: false, unauthorized: false };
  }
  const text = await r.text().catch(() => "");
  const dead = r.status === 404 && text.includes("UNREGISTERED");
  log("push-failed", { machine: t.machine, platform: "android", kind: "data", status: r.status });
  return { dead, unauthorized: r.status === 401 };
}

// ---------------------------------------------------------------- entry

// Pushes about one fax to each of the machines, one push per machine. Never
// throws.
export async function pushFax(
  env: Env,
  machines: string[],
  push: FaxPush,
  doFetch: typeof fetch = fetch,
): Promise<void> {
  try {
    const targets: Target[] = [];
    for (const machine of new Set(machines)) {
      const row = await env.DB.prepare(
        "SELECT machine, platform, token, environment FROM push_tokens WHERE machine = ?",
      )
        .bind(machine)
        .first<Target>();
      if (row) targets.push(row);
    }
    if (targets.length === 0) return;
    const now = Date.now();
    const ios = targets.filter((t) => t.platform === "ios");
    const android = targets.filter((t) => t.platform === "android");

    if (ios.length > 0) {
      if (!env.APNS_KEY_P8 || !env.APNS_KEY_ID || !env.APNS_TEAM_ID) {
        log("push-skipped", { platform: "ios", reason: "no-secrets", machines: ios.length });
      } else {
        const jwt = await apnsJwt(env.APNS_KEY_P8, env.APNS_KEY_ID, env.APNS_TEAM_ID, now);
        await Promise.all(
          ios.map(async (t) => {
            try {
              if ((await sendApns(t, push, jwt, doFetch)).dead) await dropToken(env, t, "ios");
            } catch {
              log("push-failed", { machine: t.machine, platform: "ios", error: "exception" });
            }
          }),
        );
      }
    }

    if (android.length > 0) {
      const sa = env.FCM_SERVICE_ACCOUNT ? serviceAccount(env.FCM_SERVICE_ACCOUNT) : null;
      if (!sa) {
        log("push-skipped", { platform: "android", reason: "no-secrets", machines: android.length });
      } else {
        const accessToken = await fcmAccessToken(sa, now, doFetch);
        if (accessToken) {
          await Promise.all(
            android.map(async (t) => {
              try {
                const r = await sendFcm(t, sa, accessToken, doFetch);
                if (r.dead) await dropToken(env, t, "android");
                // A rejected access token is asked for again next time.
                if (r.unauthorized) fcmTokens.delete(sa.client_email);
              } catch {
                log("push-failed", { machine: t.machine, platform: "android", error: "exception" });
              }
            }),
          );
        }
      }
    }
  } catch {
    log("push-failed", { error: "exception" });
  }
}
