import { createExecutionContext, env } from "cloudflare:test";
import { afterEach, describe, expect, it, vi } from "vitest";
import worker from "../src/index";
import { address, claim, DEV_CODE, number } from "./helpers";

// The Worker as deployed until the toll-free number is approved: ENABLE_PHONE
// "false", with the Twilio secrets set.
const OFF = {
  ENABLE_PHONE: "false",
  TWILIO_ACCOUNT_SID: "AC00000000000000000000000000000000",
  TWILIO_AUTH_TOKEN: "test-auth-token",
  TWILIO_FROM: "+18005550100",
};

async function direct(overrides: Record<string, string>, path: string, body: unknown, token?: string) {
  const headers: Record<string, string> = { "cf-connecting-ip": address(), "content-type": "application/json" };
  if (token) headers.authorization = `Bearer ${token}`;
  const req = new Request(`https://facsimile.test${path}`, { method: "POST", headers, body: JSON.stringify(body) });
  return worker.fetch(req as Parameters<typeof worker.fetch>[0], { ...env, ...overrides }, createExecutionContext());
}

afterEach(() => vi.restoreAllMocks());

describe("ENABLE_PHONE off", () => {
  it("refuses a code for a number with 403 phone-disabled, and texts nothing", async () => {
    const fetchSpy = vi.spyOn(globalThis, "fetch");
    const r = await direct(OFF, "/api/v1/verifications", { number: number() });
    expect(r.status).toBe(403);
    expect(await r.json()).toEqual({ error: "phone-disabled" });
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it("refuses to claim a number by code or by token", async () => {
    const byCode = await direct(OFF, "/api/v1/machines", {
      name: "M",
      number: number(),
      kind: "phone",
      width: 384,
      code: DEV_CODE,
    });
    expect(byCode.status).toBe(403);
    expect(await byCode.json()).toEqual({ error: "phone-disabled" });

    // A machine claimed while numbers were on cannot add another to its number.
    const held = await claim("M");
    const byToken = await direct(
      OFF,
      "/api/v1/machines",
      { name: "B", number: held.number, kind: "bridge", width: 384 },
      held.token,
    );
    expect(byToken.status).toBe(403);
    expect(await byToken.json()).toEqual({ error: "phone-disabled" });
  });

  it("still claims an email address", async () => {
    const mail = `x${crypto.randomUUID().slice(0, 8)}@example.com`;
    const dev = { ...OFF, TWILIO_ACCOUNT_SID: "", TWILIO_AUTH_TOKEN: "", TWILIO_FROM: "" };
    expect((await direct(dev, "/api/v1/verifications", { number: mail })).status).toBe(202);
    const r = await direct(dev, "/api/v1/machines", {
      name: "M",
      number: mail,
      kind: "phone",
      width: 384,
      code: DEV_CODE,
    });
    expect(r.status).toBe(201);
  });

  it('is off for anything but "true"', async () => {
    for (const v of ["", "0", "TRUE", "yes"]) {
      const r = await direct({ ENABLE_PHONE: v }, "/api/v1/verifications", { number: number() });
      expect(r.status, JSON.stringify(v)).toBe(403);
    }
    expect((await direct({ ENABLE_PHONE: "true" }, "/api/v1/verifications", { number: number() })).status).toBe(202);
  });
});
