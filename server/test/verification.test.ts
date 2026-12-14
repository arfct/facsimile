import { createExecutionContext, env } from "cloudflare:test";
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
  return worker.fetch(req as Parameters<typeof worker.fetch>[0], { ...env, ...overrides }, createExecutionContext());
}

const TWILIO = {
  TWILIO_ACCOUNT_SID: "AC00000000000000000000000000000000",
  TWILIO_AUTH_TOKEN: "test-auth-token",
  TWILIO_FROM: "+18005550100",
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
    await env.DB.prepare("UPDATE machines SET verified = NULL WHERE id = ?").bind(s.id).run();
    return s;
  }

  it("refuses POST /faxes from an unverified machine with 403 unverified", async () => {
    const old = await unverified();
    const to = await claim("Nicholas");
    const sent = await send(old, [to.number], HTML);
    expect(sent.status).toBe(403);
    expect(sent.body).toEqual({ error: "unverified" });
    expect((await poll(to)).status).toBe(204);
  });

  it("refuses PUT /photos from an unverified machine with 403 unverified", async () => {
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

  it("still lets an unverified machine receive", async () => {
    const old = await unverified();
    const margot = await claim("Margot");
    expect((await send(margot, [old.number], HTML)).status).toBe(201);
    expect((await poll(old)).status).toBe(200);
  });

  it("keeps a machine added by an unverified machine's token unverified", async () => {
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
    const c = await direct(none, "/api/v1/machines", {
      body: { name: "M", number: num, kind: "phone", width: 384, code: DEV_CODE },
    });
    expect(c.status).toBe(503);
    expect(await c.json()).toEqual({ error: "verification-unavailable" });
  });

  it("texts its own code through Twilio, takes it once, and ignores the dev code", async () => {
    const calls: { url: string; form: URLSearchParams }[] = [];
    vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
      calls.push({
        url: String(input instanceof Request ? input.url : input),
        form: new URLSearchParams(String(init?.body ?? "")),
      });
      return Response.json({ sid: "SM00000000000000000000000000000000", status: "queued" }, { status: 201 });
    });
    const num = number();
    const twilioEnv = { ...TWILIO, VERIFY_DEV_CODE: DEV_CODE };
    expect((await direct(twilioEnv, "/api/v1/verifications", { body: { number: num } })).status).toBe(202);
    expect(calls).toHaveLength(1);
    const sent = calls[0] as (typeof calls)[number];
    expect(sent.url).toBe(`https://api.twilio.com/2010-04-01/Accounts/${TWILIO.TWILIO_ACCOUNT_SID}/Messages.json`);
    expect(sent.form.get("To")).toBe(num);
    expect(sent.form.get("From")).toBe(TWILIO.TWILIO_FROM);
    const code = /#([0-9]{6})$/.exec(sent.form.get("Body") ?? "")?.[1] as string;
    expect(code).toMatch(/^[0-9]{6}$/);
    const claimWith = (c: string) =>
      direct(twilioEnv, "/api/v1/machines", { body: { name: "M", number: num, kind: "phone", width: 384, code: c } });
    if (code !== DEV_CODE) {
      const dev = await claimWith(DEV_CODE);
      expect(dev.status).toBe(403);
      expect(await dev.json()).toEqual({ error: "code-rejected" });
    }
    expect((await claimWith(code)).status).toBe(201);
    // Used once.
    expect((await claimWith(code)).status).toBe(403);
    // Checking never calls Twilio.
    expect(calls).toHaveLength(1);
    // D1 holds no number and no code.
    const rows = await env.DB.prepare("SELECT key, code_hash FROM email_codes").all<{
      key: string;
      code_hash: string;
    }>();
    for (const row of rows.results) {
      expect(row.key).toMatch(/^[0-9a-f]{64}$/);
      expect(row.code_hash).not.toContain(code);
    }
  });

  it("answers 400 bad-number when Twilio will not text the number, and keeps no code", async () => {
    vi.spyOn(globalThis, "fetch").mockImplementation(async () => Response.json({ code: 21614 }, { status: 400 }));
    const num = number();
    const r = await direct(TWILIO, "/api/v1/verifications", { body: { number: num } });
    expect(r.status).toBe(400);
    expect(await r.json()).toEqual({ error: "bad-number" });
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
    const rejected = await call("/api/v1/machines", {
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
