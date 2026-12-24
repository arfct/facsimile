import { env } from "cloudflare:test";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import worker from "../src/index";
import { call, claim, type Machine, number } from "./helpers";

type Req = { url: string; method: string; headers: Headers; body: string };

function pem(label: string, der: ArrayBuffer): string {
  const b64 = btoa(String.fromCharCode(...new Uint8Array(der)));
  return `-----BEGIN ${label}-----\n${b64.match(/.{1,64}/g)?.join("\n")}\n-----END ${label}-----\n`;
}

const b64urlBytes = (s: string) =>
  Uint8Array.from(
    atob(
      s
        .replace(/-/g, "+")
        .replace(/_/g, "/")
        .padEnd(Math.ceil(s.length / 4) * 4, "="),
    ),
    (c) => c.charCodeAt(0),
  );
const part = (jwt: string, n: number) => JSON.parse(new TextDecoder().decode(b64urlBytes(jwt.split(".")[n] as string)));

let apnsKey: CryptoKeyPair;
let fcmKey: CryptoKeyPair;
let SECRETS: Record<string, string>;

beforeAll(async () => {
  apnsKey = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, [
    "sign",
    "verify",
  ])) as CryptoKeyPair;
  fcmKey = (await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"],
  )) as CryptoKeyPair;
  SECRETS = {
    APNS_KEY_P8: pem("PRIVATE KEY", (await crypto.subtle.exportKey("pkcs8", apnsKey.privateKey)) as ArrayBuffer),
    APNS_KEY_ID: "KEY1234567",
    APNS_TEAM_ID: "TEAM123456",
    FCM_SERVICE_ACCOUNT: JSON.stringify({
      client_email: "push@proj-1.iam.gserviceaccount.com",
      private_key: pem("PRIVATE KEY", (await crypto.subtle.exportKey("pkcs8", fcmKey.privateKey)) as ArrayBuffer),
      project_id: "proj-1",
    }),
  };
});

afterEach(() => vi.restoreAllMocks());

// Records every outbound request; `reply` answers by request.
function stubFetch(reply: (r: Req) => Response = () => new Response(null, { status: 200 })) {
  const seen: Req[] = [];
  vi.spyOn(globalThis, "fetch").mockImplementation((async (input: RequestInfo | URL, init?: RequestInit) => {
    const r = {
      url: String(input),
      method: init?.method ?? "GET",
      headers: new Headers(init?.headers),
      body: String(init?.body ?? ""),
    };
    seen.push(r);
    if (r.url === "https://oauth2.googleapis.com/token") {
      return Response.json({ access_token: "ya29.test", expires_in: 3600 });
    }
    return reply(r);
  }) as typeof fetch);
  return seen;
}

// Runs the Worker with `secrets` and waits for what it hands to waitUntil.
async function run(path: string, opts: { method: string; token: string; body?: unknown }, secrets = SECRETS) {
  const pending: Promise<unknown>[] = [];
  const ctx = { waitUntil: (p: Promise<unknown>) => void pending.push(p), passThroughOnException() {} };
  const req = new Request(`https://facsimile.test${path}`, {
    method: opts.method,
    headers: { authorization: `Bearer ${opts.token}`, "content-type": "application/json" },
    body: opts.body === undefined ? undefined : JSON.stringify(opts.body),
  });
  const res = await worker.fetch(
    req as Parameters<typeof worker.fetch>[0],
    { ...env, ...secrets },
    ctx as unknown as ExecutionContext,
  );
  await Promise.all(pending);
  return res;
}

const sendTo = (from: Machine, to: Machine, secrets = SECRETS) =>
  run(
    "/api/v1/faxes",
    {
      method: "POST",
      token: from.token,
      body: { id: crypto.randomUUID(), to: [to.number], html: "<p>hi</p>" },
    },
    secrets,
  );

const register = (m: Machine, body: unknown, token = m.token) =>
  call(`/v1/machines/${m.id}/push`, { method: "PUT", token, body });

const rowOf = (m: Machine) =>
  env.DB.prepare("SELECT platform, token, environment FROM push_tokens WHERE machine = ?")
    .bind(m.id)
    .first<{ platform: string; token: string; environment: string | null }>();

const startTokenOf = (m: Machine) =>
  env.DB.prepare("SELECT start_token FROM push_tokens WHERE machine = ?")
    .bind(m.id)
    .first<string | null>("start_token");

const hexToken = () =>
  [...crypto.getRandomValues(new Uint8Array(32))].map((b) => b.toString(16).padStart(2, "0")).join("");

describe("push token routes", () => {
  it("registers, replaces and deletes a token, 204 each", async () => {
    const m = await claim("A");
    const first = hexToken();
    expect((await register(m, { platform: "ios", token: first, environment: "sandbox" })).status).toBe(204);
    expect(await rowOf(m)).toEqual({ platform: "ios", token: first, environment: "sandbox" });
    expect((await register(m, { platform: "android", token: "fcm-token-1" })).status).toBe(204);
    expect(await rowOf(m)).toEqual({ platform: "android", token: "fcm-token-1", environment: null });
    const r = await call(`/v1/machines/${m.id}/push`, { method: "DELETE", token: m.token });
    expect(r.status).toBe(204);
    expect(await rowOf(m)).toBeNull();
    expect((await call(`/v1/machines/${m.id}/push`, { method: "DELETE", token: m.token })).status).toBe(204);
  });

  it("defaults an iOS token's environment to production", async () => {
    const m = await claim("A");
    await register(m, { platform: "ios", token: hexToken() });
    expect((await rowOf(m))?.environment).toBe("production");
  });

  it("moves a token registered by another machine", async () => {
    const a = await claim("A");
    const b = await claim("B");
    const t = hexToken();
    await register(a, { platform: "ios", token: t });
    expect((await register(b, { platform: "ios", token: t })).status).toBe(204);
    expect(await rowOf(a)).toBeNull();
    expect((await rowOf(b))?.token).toBe(t);
  });

  it("needs the machine's own bearer token", async () => {
    const a = await claim("A");
    const b = await claim("B");
    const body = { platform: "ios", token: hexToken() };
    expect((await call(`/v1/machines/${a.id}/push`, { method: "PUT", body })).status).toBe(401);
    expect((await register(a, body, b.token)).status).toBe(403);
    expect((await call(`/v1/machines/${a.id}/push`, { method: "DELETE", token: b.token })).status).toBe(403);
    expect(await rowOf(a)).toBeNull();
  });

  it("rejects a bad body with 400", async () => {
    const m = await claim("A");
    const bad = (body: unknown) => register(m, body).then((r) => r.status);
    expect(await bad({ platform: "windows", token: "x" })).toBe(400);
    expect(await bad({ platform: "ios" })).toBe(400);
    expect(await bad({ platform: "ios", token: "" })).toBe(400);
    expect(await bad({ platform: "ios", token: "a b" })).toBe(400);
    expect(await bad({ platform: "ios", token: "abc", environment: "staging" })).toBe(400);
    expect(await bad({ platform: "android", token: "abc", environment: "sandbox" })).toBe(400);
    expect(await bad({ platform: "ios", token: "abc", startToken: "" })).toBe(400);
    expect(await bad({ platform: "ios", token: "abc", startToken: "a b" })).toBe(400);
    expect(await bad({ platform: "ios", token: "abc", startToken: 7 })).toBe(400);
    expect(await bad({ platform: "android", token: "abc", startToken: "abc" })).toBe(400);
    expect(await bad({ platform: "ios", token: "abc", alerts: "no" })).toBe(400);
    expect(await bad({ platform: "android", token: "abc", alerts: false })).toBe(400);
    expect(await rowOf(m)).toBeNull();
  });

  it("keeps an iOS start token, and forgets it when a registration leaves it out", async () => {
    const m = await claim("A");
    const t = hexToken();
    const start = hexToken();
    expect((await register(m, { platform: "ios", token: t, startToken: start })).status).toBe(204);
    expect(await startTokenOf(m)).toBe(start);
    expect((await register(m, { platform: "ios", token: t })).status).toBe(204);
    expect(await startTokenOf(m)).toBeNull();
  });
});

describe("push on send", () => {
  it("sends iOS an alert and a background push, with the plan's headers and payloads", async () => {
    const from = await claim("S");
    const to = await claim("R");
    const t = hexToken();
    await register(to, { platform: "ios", token: t, environment: "sandbox" });
    const seen = stubFetch();
    const sent = await sendTo(from, to);
    expect(sent.status).toBe(201);
    const { id: faxId, ref: faxRef } = (await sent.json()) as { id: string; ref: string };
    expect(faxRef).toMatch(/^FX-\d{6}$/);

    expect(seen).toHaveLength(2);
    const alert = seen.find((r) => r.headers.get("apns-push-type") === "alert") as Req;
    const bg = seen.find((r) => r.headers.get("apns-push-type") === "background") as Req;
    for (const r of [alert, bg]) {
      expect(r.url).toBe(`https://api.sandbox.push.apple.com/3/device/${t}`);
      expect(r.method).toBe("POST");
      expect(r.headers.get("apns-topic")).toBe("com.artifact.facsimile");
    }
    expect(alert.headers.get("apns-priority")).toBe("10");
    expect(alert.headers.get("apns-collapse-id")).toBe(faxId);
    expect(JSON.parse(alert.body)).toEqual({
      aps: {
        alert: { title: "INCOMING FAX", body: `FROM ~${from.handle}` },
        sound: "fax_notify.wav",
        "thread-id": "faxes",
      },
      ref: faxRef,
    });
    expect(bg.headers.get("apns-priority")).toBe("5");
    expect(bg.headers.get("apns-collapse-id")).toBeNull();
    expect(JSON.parse(bg.body)).toEqual({ aps: { "content-available": 1 } });

    const auth = alert.headers.get("authorization") as string;
    expect(auth.startsWith("bearer ")).toBe(true);
    const jwt = auth.slice(7);
    expect(part(jwt, 0)).toEqual({ alg: "ES256", kid: "KEY1234567" });
    expect(part(jwt, 1).iss).toBe("TEAM123456");
    const ok = await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      apnsKey.publicKey,
      b64urlBytes(jwt.split(".")[2] as string),
      new TextEncoder().encode(jwt.split(".").slice(0, 2).join(".")),
    );
    expect(ok).toBe(true);
  });

  it("uses the production host unless the token is sandbox, and reuses the provider token", async () => {
    const from = await claim("S");
    const to = await claim("R");
    await register(to, { platform: "ios", token: hexToken(), environment: "production" });
    const seen = stubFetch();
    await sendTo(from, to);
    await sendTo(from, to);
    expect(seen).toHaveLength(4);
    expect(seen.every((r) => r.url.startsWith("https://api.push.apple.com/3/device/"))).toBe(true);
    expect(new Set(seen.map((r) => r.headers.get("authorization"))).size).toBe(1);
  });

  it("sends Android one high-priority data message after exchanging a service account JWT", async () => {
    const from = await claim("S");
    const to = await claim("R");
    await register(to, { platform: "android", token: "fcm-device-token" });
    const seen = stubFetch();
    expect((await sendTo(from, to)).status).toBe(201);

    const exchange = seen.find((r) => r.url === "https://oauth2.googleapis.com/token");
    const message = seen.find((r) => r.url.startsWith("https://fcm.googleapis.com/"));
    expect(exchange).toBeDefined();
    const form = new URLSearchParams(exchange?.body);
    expect(form.get("grant_type")).toBe("urn:ietf:params:oauth:grant-type:jwt-bearer");
    const assertion = form.get("assertion") as string;
    expect(part(assertion, 0)).toEqual({ alg: "RS256", typ: "JWT" });
    const claims = part(assertion, 1);
    expect(claims).toMatchObject({
      iss: "push@proj-1.iam.gserviceaccount.com",
      scope: "https://www.googleapis.com/auth/firebase.messaging",
      aud: "https://oauth2.googleapis.com/token",
    });
    expect(claims.exp - claims.iat).toBe(3600);
    const ok = await crypto.subtle.verify(
      "RSASSA-PKCS1-v1_5",
      fcmKey.publicKey,
      b64urlBytes(assertion.split(".")[2] as string),
      new TextEncoder().encode(assertion.split(".").slice(0, 2).join(".")),
    );
    expect(ok).toBe(true);

    expect(message?.url).toBe("https://fcm.googleapis.com/v1/projects/proj-1/messages:send");
    expect(message?.method).toBe("POST");
    expect(message?.headers.get("authorization")).toBe("Bearer ya29.test");
    expect(JSON.parse(message?.body as string)).toEqual({
      message: { token: "fcm-device-token", android: { priority: "HIGH" }, data: { kind: "fax" } },
    });
  });

  it("pushes once per machine, to each machine on the number", async () => {
    const from = await claim("S");
    const num = number();
    const one = await claim("R1", num);
    const two = await claim("R2", num);
    await register(one, { platform: "android", token: "fcm-one" });
    await register(two, { platform: "android", token: "fcm-two" });
    const seen = stubFetch();
    await sendTo(from, one);
    const sends = seen.filter((r) => r.url.includes("messages:send"));
    expect(sends.map((r) => JSON.parse(r.body).message.token).sort()).toEqual(["fcm-one", "fcm-two"]);
  });

  it("pushes nothing to a machine with no token", async () => {
    const from = await claim("S");
    const to = await claim("R");
    const seen = stubFetch();
    expect((await sendTo(from, to)).status).toBe(201);
    expect(seen).toHaveLength(0);
  });

  it("makes no outbound call without secrets, and the send is still 201", async () => {
    const from = await claim("S");
    const ios = await claim("I");
    const android = await claim("A");
    await register(ios, { platform: "ios", token: hexToken() });
    await register(android, { platform: "android", token: "fcm-x" });
    const seen = stubFetch();
    const blank = { APNS_KEY_P8: "", APNS_KEY_ID: "", APNS_TEAM_ID: "", FCM_SERVICE_ACCOUNT: "" };
    expect((await sendTo(from, ios, blank)).status).toBe(201);
    expect((await sendTo(from, android, blank)).status).toBe(201);
    expect(seen).toHaveLength(0);
    // The tokens stay for when the secrets are set.
    expect(await rowOf(ios)).not.toBeNull();
  });

  it("skips a platform whose secrets are partial, and sends the other", async () => {
    const from = await claim("S");
    const ios = await claim("I");
    const android = await claim("A");
    await register(ios, { platform: "ios", token: hexToken() });
    await register(android, { platform: "android", token: "fcm-y" });
    const seen = stubFetch();
    await sendTo(from, ios, { ...SECRETS, APNS_TEAM_ID: "" });
    expect(seen).toHaveLength(0);
    await sendTo(from, android, { ...SECRETS, APNS_TEAM_ID: "" });
    expect(seen.some((r) => r.url.includes("messages:send"))).toBe(true);
  });

  it("does not fail the send when a push errors or the network throws", async () => {
    const from = await claim("S");
    const ios = await claim("I");
    const android = await claim("A");
    await register(ios, { platform: "ios", token: hexToken() });
    await register(android, { platform: "android", token: "fcm-z" });
    stubFetch(() => new Response("{}", { status: 500 }));
    expect((await sendTo(from, ios)).status).toBe(201);
    expect((await sendTo(from, android)).status).toBe(201);
    vi.restoreAllMocks();
    vi.spyOn(globalThis, "fetch").mockRejectedValue(new Error("offline"));
    expect((await sendTo(from, ios)).status).toBe(201);
    expect((await sendTo(from, android)).status).toBe(201);
    expect(await rowOf(ios)).not.toBeNull();
    expect(await rowOf(android)).not.toBeNull();
  });

  it("logs IDs only: no token, handle or number", async () => {
    const from = await claim("S");
    const to = await claim("R");
    const t = hexToken();
    await register(to, { platform: "ios", token: t });
    stubFetch();
    const logged = vi.spyOn(console, "log");
    await sendTo(from, to);
    const text = logged.mock.calls.map((c) => c.join(" ")).join("\n");
    expect(text).toContain("push-sent");
    for (const secret of [t, from.handle, from.number, to.number, SECRETS.APNS_KEY_P8]) {
      expect(text).not.toContain(secret);
    }
  });
});

describe("alerts off", () => {
  it("sends only the background push, and the alert again once turned on", async () => {
    const from = await claim("S");
    const to = await claim("R");
    const reg = { platform: "ios", token: hexToken(), startToken: hexToken() };
    await register(to, { ...reg, alerts: false });
    const seen = stubFetch();
    await sendTo(from, to);
    expect(seen.map((r) => r.headers.get("apns-push-type"))).toEqual(["background"]);
    seen.length = 0;
    await register(to, { ...reg, alerts: true });
    await sendTo(from, to);
    expect(seen.map((r) => r.headers.get("apns-push-type")).sort()).toEqual(["alert", "background", "liveactivity"]);
  });
});

describe("Live Activity push-to-start", () => {
  it("sends a third push to the start token, with the plan's headers and payload", async () => {
    const from = await claim("S");
    const to = await claim("R");
    const t = hexToken();
    const start = hexToken();
    await register(to, { platform: "ios", token: t, environment: "sandbox", startToken: start });
    const seen = stubFetch();
    const before = Math.floor(Date.now() / 1000);
    const sent = await sendTo(from, to);
    const { ref: faxRef } = (await sent.json()) as { ref: string };
    expect(seen).toHaveLength(3);
    const la = seen.find((r) => r.headers.get("apns-push-type") === "liveactivity") as Req;
    expect(la.url).toBe(`https://api.sandbox.push.apple.com/3/device/${start}`);
    expect(la.headers.get("apns-topic")).toBe("com.artifact.facsimile.push-type.liveactivity");
    expect(la.headers.get("apns-priority")).toBe("10");
    expect(la.headers.get("authorization")?.startsWith("bearer ")).toBe(true);
    const body = JSON.parse(la.body);
    expect(body.aps.timestamp).toBeGreaterThanOrEqual(before);
    expect(body.aps["stale-date"]).toBe(body.aps.timestamp + 600);
    expect(body).toEqual({
      aps: {
        timestamp: body.aps.timestamp,
        event: "start",
        "attributes-type": "FaxActivityAttributes",
        attributes: { kind: "print", party: `FROM ~${from.handle}`, key: faxRef },
        "content-state": { phase: "waiting", status: "WAITING FOR PRINTER", step: 1 },
        "stale-date": body.aps["stale-date"],
        alert: { title: "INCOMING FAX", body: `FROM ~${from.handle}` },
      },
    });
    // The other two go to the push token as before.
    expect(seen.filter((r) => r.url.endsWith(t))).toHaveLength(2);
  });

  it("builds a payload with no party for a fax with no sender", async () => {
    const { liveActivityStart } = await import("../src/push");
    const p = liveActivityStart({ fax: "f", ref: "FX-000001", from: null }, 1_700_000_000_500) as {
      aps: Record<string, unknown>;
    };
    expect(p.aps.timestamp).toBe(1_700_000_000);
    expect(p.aps.attributes).toEqual({ kind: "print", party: "", key: "FX-000001" });
    expect(p.aps.alert).toEqual({ title: "INCOMING FAX", body: "NEW FAX" });
  });

  it("clears a dead start token and keeps the push token", async () => {
    const from = await claim("S");
    const to = await claim("R");
    const t = hexToken();
    await register(to, { platform: "ios", token: t, startToken: hexToken() });
    stubFetch((r) =>
      r.headers.get("apns-push-type") === "liveactivity"
        ? Response.json({ reason: "Unregistered" }, { status: 410 })
        : new Response(null, { status: 200 }),
    );
    await sendTo(from, to);
    expect((await rowOf(to))?.token).toBe(t);
    expect(await startTokenOf(to)).toBeNull();
  });

  it("logs no start token", async () => {
    const from = await claim("S");
    const to = await claim("R");
    const start = hexToken();
    await register(to, { platform: "ios", token: hexToken(), startToken: start });
    stubFetch();
    const logged = vi.spyOn(console, "log");
    await sendTo(from, to);
    expect(logged.mock.calls.map((c) => c.join(" ")).join("\n")).not.toContain(start);
  });
});

describe("dead tokens", () => {
  it("deletes an iOS token on 410", async () => {
    const from = await claim("S");
    const to = await claim("R");
    await register(to, { platform: "ios", token: hexToken() });
    stubFetch(() => Response.json({ reason: "Unregistered" }, { status: 410 }));
    await sendTo(from, to);
    expect(await rowOf(to)).toBeNull();
  });

  it("deletes an iOS token on 400 BadDeviceToken, but not on other 400s", async () => {
    const from = await claim("S");
    const to = await claim("R");
    await register(to, { platform: "ios", token: hexToken() });
    stubFetch(() => Response.json({ reason: "PayloadEmpty" }, { status: 400 }));
    await sendTo(from, to);
    expect(await rowOf(to)).not.toBeNull();
    vi.restoreAllMocks();
    stubFetch(() => Response.json({ reason: "BadDeviceToken" }, { status: 400 }));
    await sendTo(from, to);
    expect(await rowOf(to)).toBeNull();
  });

  it("deletes an Android token on 404 UNREGISTERED, but not on other errors", async () => {
    const from = await claim("S");
    const to = await claim("R");
    await register(to, { platform: "android", token: "fcm-dead" });
    stubFetch(() => Response.json({ error: { status: "INTERNAL" } }, { status: 500 }));
    await sendTo(from, to);
    expect(await rowOf(to)).not.toBeNull();
    vi.restoreAllMocks();
    stubFetch(() =>
      Response.json(
        { error: { code: 404, status: "NOT_FOUND", details: [{ errorCode: "UNREGISTERED" }] } },
        { status: 404 },
      ),
    );
    await sendTo(from, to);
    expect(await rowOf(to)).toBeNull();
  });
});

describe("push on a claim that delivers held faxes", () => {
  it("sends one push for the machine however many faxes it gets", async () => {
    const from = await claim("S");
    const num = number();
    const first = await claim("R1", num);
    // Two faxes sent while the number has a machine that never printed them.
    for (let i = 0; i < 2; i++) await sendTo(from, first);
    await register(first, { platform: "android", token: "fcm-held" });
    const seen = stubFetch();
    // A new machine on the number is delivered both held faxes, at claim.
    const second = await claim("R2", num, first.token);
    expect(second.id).not.toBe(first.id);
    // The new machine has no token yet, so the claim pushes nothing.
    expect(seen).toHaveLength(0);
  });

  it("pushFax sends a machine one push however often it is listed", async () => {
    const { pushFax } = await import("../src/push");
    const to = await claim("R");
    await register(to, { platform: "android", token: "fcm-once" });
    const seen = stubFetch();
    await pushFax({ ...env, ...SECRETS }, [to.id, to.id], { fax: crypto.randomUUID(), ref: "FX-000001", from: null });
    expect(seen.filter((r) => r.url.includes("messages:send"))).toHaveLength(1);
  });
});
