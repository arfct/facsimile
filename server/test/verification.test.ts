import { env } from "cloudflare:test";
import { afterEach, describe, expect, it, vi } from "vitest";
import worker from "../src/index";
import { CODES_PER_ADDRESS, CODES_PER_NUMBER } from "../src/verify";
import { address, call, claim, DEV_CODE, number, poll, requestCode, send } from "./helpers";

const HTML = "<article><p>Hi</p></article>";
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 4]);

// Calls the Worker directly with some of its bindings changed: a missing
// provider, or Twilio secrets beside the dev code.
async function direct(
  overrides: Record<string, string>,
  path: string,
  init: { method?: string; body?: unknown; token?: string; ip?: string } = {},
): Promise<Response> {
  const headers: Record<string, string> = { "cf-connecting-ip": init.ip ?? address() };
  if (init.body !== undefined) headers["content-type"] = "application/json";
  if (init.token) headers.authorization = `Bearer ${init.token}`;
  const req = new Request(`https://facsimile.test${path}`, {
    method: init.method ?? "POST",
    headers,
    body: init.body === undefined ? undefined : JSON.stringify(init.body),
  });
  return worker.fetch(req as Parameters<typeof worker.fetch>[0], { ...env, ...overrides });
}

const TWILIO = {
  TWILIO_ACCOUNT_SID: "AC00000000000000000000000000000000",
  TWILIO_AUTH_TOKEN: "test-auth-token",
  TWILIO_VERIFY_SERVICE_SID: "VA00000000000000000000000000000000",
};

afterEach(() => {
  vi.restoreAllMocks();
});

describe("asking for a code", () => {
  it("returns 202", async () => {
    const r = await requestCode(number());
    expect(r.status).toBe(202);
  });

  it("refuses a bad number with 400", async () => {
    const r = await requestCode("5550142");
    expect(r.status).toBe(400);
    expect(await r.json()).toEqual({ error: "bad-number" });
  });

  it(`allows ${CODES_PER_NUMBER} an hour for a number, then 429`, async () => {
    const num = number();
    for (let i = 0; i < CODES_PER_NUMBER; i++) expect((await requestCode(num)).status).toBe(202);
    const r = await requestCode(num);
    expect(r.status).toBe(429);
    expect(await r.json()).toEqual({ error: "too-many-requests" });
    // Another number is not limited by it.
    expect((await requestCode(number())).status).toBe(202);
  });

  it(`allows ${CODES_PER_ADDRESS} an hour from an address, then 429`, async () => {
    const ip = address();
    for (let i = 0; i < CODES_PER_ADDRESS; i++) expect((await requestCode(number(), ip)).status).toBe(202);
    const r = await requestCode(number(), ip);
    expect(r.status).toBe(429);
    expect(await r.json()).toEqual({ error: "too-many-requests" });
    expect((await requestCode(number(), address())).status).toBe(202);
  });

  it("forgets requests older than an hour and stores no number", async () => {
    const num = number();
    for (let i = 0; i < CODES_PER_NUMBER; i++) expect((await requestCode(num)).status).toBe(202);
    // Age every row by an hour: the number may ask again, and the old rows go.
    await env.DB.prepare("UPDATE verification_requests SET created = created - 3600001").run();
    expect((await requestCode(num)).status).toBe(202);
    const rows = await env.DB.prepare("SELECT key, created FROM verification_requests").all<{
      key: string;
      created: number;
    }>();
    expect(rows.results.length).toBeGreaterThanOrEqual(2);
    for (const row of rows.results) {
      expect(row.created).toBeGreaterThan(Date.now() - 3600000);
      expect(row.key).toMatch(/^(number|address):[0-9a-f]{64}$/);
      expect(row.key).not.toContain(num.slice(1));
    }
  });
});

describe("sending needs a verified number", () => {
  async function unverified() {
    const s = await claim("Old");
    await env.DB.prepare("UPDATE stations SET verified = NULL WHERE id = ?").bind(s.id).run();
    return s;
  }

  it("refuses POST /faxes from an unverified station with 403 unverified", async () => {
    const old = await unverified();
    const to = await claim("Nicholas");
    const sent = await send(old, [to.number], HTML);
    expect(sent.status).toBe(403);
    expect(sent.body).toEqual({ error: "unverified" });
    expect((await poll(to)).status).toBe(204);
  });

  it("refuses PUT /photos from an unverified station with 403 unverified", async () => {
    const old = await unverified();
    const r = await call(`/api/v1/photos/${crypto.randomUUID()}`, {
      method: "PUT",
      token: old.token,
      body: JPEG,
      headers: { "content-type": "image/jpeg" },
    });
    expect(r.status).toBe(403);
    expect(await r.json()).toEqual({ error: "unverified" });
  });

  it("still lets an unverified station receive", async () => {
    const old = await unverified();
    const margot = await claim("Margot");
    expect((await send(margot, [old.number], HTML)).status).toBe(201);
    expect((await poll(old)).status).toBe(200);
  });

  it("keeps a station added by an unverified station's token unverified", async () => {
    const old = await unverified();
    const bridge = await claim("Old printer", old.number, old.token);
    const to = await claim("Nicholas");
    expect((await send(bridge, [to.number], HTML)).body).toEqual({ error: "unverified" });
    // A code proves the number again.
    const fresh = await claim("Old phone", old.number);
    expect((await send(fresh, [to.number], HTML)).status).toBe(201);
  });
});

describe("the provider", () => {
  it("answers 503 verification-unavailable with no provider", async () => {
    const none = { VERIFY_DEV_CODE: "" };
    const num = number();
    const r = await direct(none, "/api/v1/verifications", { body: { number: num } });
    expect(r.status).toBe(503);
    expect(await r.json()).toEqual({ error: "verification-unavailable" });
    const c = await direct(none, "/api/v1/stations", {
      body: { name: "M", number: num, kind: "phone", width: 384, code: DEV_CODE },
    });
    expect(c.status).toBe(503);
    expect(await c.json()).toEqual({ error: "verification-unavailable" });
  });

  it("ignores the dev code when the Twilio secrets are present", async () => {
    const calls: { url: string; body: string }[] = [];
    vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
      const url = String(input instanceof Request ? input.url : input);
      calls.push({ url, body: String(init?.body ?? "") });
      if (url.endsWith("/Verifications")) return Response.json({ status: "pending" }, { status: 201 });
      // Twilio has no pending verification the dev code would match.
      return Response.json({ code: 20404 }, { status: 404 });
    });
    const num = number();
    const twilioEnv = { ...TWILIO, VERIFY_DEV_CODE: DEV_CODE };
    expect((await direct(twilioEnv, "/api/v1/verifications", { body: { number: num } })).status).toBe(202);
    const c = await direct(twilioEnv, "/api/v1/stations", {
      body: { name: "M", number: num, kind: "phone", width: 384, code: DEV_CODE },
    });
    expect(c.status).toBe(403);
    expect(await c.json()).toEqual({ error: "code-rejected" });
    expect(calls.map((x) => x.url)).toEqual([
      `https://verify.twilio.com/v2/Services/${TWILIO.TWILIO_VERIFY_SERVICE_SID}/Verifications`,
      `https://verify.twilio.com/v2/Services/${TWILIO.TWILIO_VERIFY_SERVICE_SID}/VerificationCheck`,
    ]);
  });

  it("claims through Twilio when it approves the code", async () => {
    vi.spyOn(globalThis, "fetch").mockImplementation(async () => Response.json({ status: "approved" }));
    const c = await direct(TWILIO, "/api/v1/stations", {
      body: { name: "M", number: number(), kind: "phone", width: 384, code: "482913" },
    });
    expect(c.status).toBe(201);
  });

  it("answers 503 when Twilio refuses our credentials", async () => {
    vi.spyOn(globalThis, "fetch").mockImplementation(async () => Response.json({ code: 20003 }, { status: 401 }));
    const r = await direct(TWILIO, "/api/v1/verifications", { body: { number: number() } });
    expect(r.status).toBe(503);
    expect(await r.json()).toEqual({ error: "verification-unavailable" });
  });
});

describe("logs", () => {
  it("never hold a number, a code or a token", async () => {
    const lines: string[] = [];
    const capture = (...a: unknown[]) => {
      lines.push(a.map(String).join(" "));
    };
    for (const m of ["log", "info", "warn", "error", "debug"] as const) {
      vi.spyOn(console, m).mockImplementation(capture);
    }
    const num = number();
    expect((await requestCode(num)).status).toBe(202);
    const rejected = await call("/api/v1/stations", {
      method: "POST",
      body: { name: "M", number: num, kind: "phone", width: 384, code: "987654" },
    });
    expect(rejected.status).toBe(403);
    const margot = await claim("Margot", num);
    const bridge = await claim("Margot printer", num, margot.token);
    const nicholas = await claim("Nicholas");
    expect((await send(margot, [nicholas.number], HTML)).status).toBe(201);
    for (let i = 0; i < CODES_PER_NUMBER; i++) await requestCode(num);
    // The Twilio path too, including its failures.
    vi.spyOn(globalThis, "fetch").mockImplementation(async () => Response.json({}, { status: 500 }));
    expect((await direct(TWILIO, "/api/v1/verifications", { body: { number: number() } })).status).toBe(503);

    const all = lines.join("\n");
    expect(lines.length).toBeGreaterThan(3);
    for (const secret of [
      num,
      num.slice(1),
      num.slice(-7),
      nicholas.number.slice(-7),
      DEV_CODE,
      "987654",
      margot.token,
      bridge.token,
      nicholas.token,
      TWILIO.TWILIO_AUTH_TOKEN,
    ]) {
      expect(all).not.toContain(secret);
    }
  });
});
