import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { call, claim, DEV_CODE, number, poll, requestCode, send } from "./helpers";

const machine = (num: string, extra: Record<string, unknown> = {}) => ({
  name: "Margot",
  number: num,
  kind: "phone",
  width: 384,
  ...extra,
});

describe("claiming a number", () => {
  it("returns a machine id and a token for a good code", async () => {
    const num = number();
    expect((await requestCode(num)).status).toBe(202);
    const r = await call("/api/v1/machines", { method: "POST", body: machine(num, { code: DEV_CODE }) });
    expect(r.status).toBe(201);
    const b = (await r.json()) as Record<string, unknown>;
    expect(b.id).toMatch(/^[0-9a-f-]{36}$/);
    expect(b.token).toMatch(/^fx_[A-Za-z0-9_-]{43}$/);
    expect(b).toMatchObject({ number: num, name: "Margot", kind: "phone", width: 384 });
    const row = await env.DB.prepare("SELECT verified FROM stations WHERE id = ?")
      .bind(b.id)
      .first<{ verified: number | null }>();
    expect(row?.verified).toBeTypeOf("number");
  });

  it("still answers at the old /stations paths, for builds already installed", async () => {
    const num = number();
    const r = await call("/api/v1/stations", { method: "POST", body: machine(num, { code: DEV_CODE }) });
    expect(r.status).toBe(201);
    const b = (await r.json()) as { id: string; token: string };
    const p = await call(`/v1/stations/${b.id}/poll?wait=0`, { token: b.token });
    expect(p.status).toBe(204);
    const j = await call(`/v1/stations/${b.id}/journal`, { token: b.token });
    expect(j.status).toBe(200);
    expect(await j.json()).toEqual({ transmissions: [] });
  });

  it("refuses a wrong code with 403 code-rejected", async () => {
    const num = number();
    const r = await call("/api/v1/machines", { method: "POST", body: machine(num, { code: "123456" }) });
    expect(r.status).toBe(403);
    expect(await r.json()).toEqual({ error: "code-rejected" });
    // Nothing was claimed.
    expect(await env.DB.prepare("SELECT 1 FROM numbers WHERE number = ?").bind(num).first()).toBeNull();
  });

  it("refuses a claim with neither code nor token with 401 verification-required", async () => {
    const r = await call("/api/v1/machines", { method: "POST", body: machine(number()) });
    expect(r.status).toBe(401);
    expect(await r.json()).toEqual({ error: "verification-required" });
    const r2 = await call("/api/v1/machines", { method: "POST", token: "fx_nope", body: machine(number()) });
    expect(r2.status).toBe(401);
    expect(await r2.json()).toEqual({ error: "verification-required" });
  });

  it("refuses a code that is not digits with 400", async () => {
    for (const code of [123456, "12a456", "12", ""]) {
      const r = await call("/api/v1/machines", { method: "POST", body: machine(number(), { code }) });
      expect(r.status, String(code)).toBe(400);
      expect(await r.json()).toEqual({ error: "bad-code" });
    }
  });

  it("adds a second machine to a claimed number with a fresh code", async () => {
    const num = number();
    const first = await claim("Margot", num);
    const second = await claim("Margot phone 2", num);
    expect(second.id).not.toBe(first.id);
    // Both machines on the number receive.
    const sender = await claim("Nicholas");
    const sent = await send(sender, [num], "<article><p>Hi</p></article>");
    expect(sent.status).toBe(201);
    expect(sent.body.transmissions).toHaveLength(2);
    expect((await poll(first)).status).toBe(200);
    expect((await poll(second)).status).toBe(200);
  });

  it("adds a bridge with the number's token and no code, verified", async () => {
    const num = number();
    const first = await claim("Margot", num);
    const r = await call("/api/v1/machines", {
      method: "POST",
      token: first.token,
      body: { name: "Margot printer", number: num, kind: "bridge", width: 576 },
    });
    expect(r.status).toBe(201);
    const second = (await r.json()) as { id: string; token: string; number: string };
    expect(second.id).not.toBe(first.id);
    expect(second.token).not.toBe(first.token);
    // The second machine's token works on its own, and it may send.
    const j = await call(`/v1/machines/${second.id}/journal`, { token: second.token });
    expect(j.status).toBe(200);
    const other = await claim("Nicholas");
    expect((await send(second, [other.number], "<article><p>Hi</p></article>")).status).toBe(201);
  });

  it("refuses the token of a machine on another number with 403", async () => {
    const num = number();
    await claim("Margot", num);
    const other = await claim("Nicholas");
    const r = await call("/api/v1/machines", {
      method: "POST",
      token: other.token,
      body: { name: "Impostor", number: num, kind: "phone", width: 384 },
    });
    expect(r.status).toBe(403);
    expect(await r.json()).toEqual({ error: "forbidden" });
  });

  it("rejects bad input", async () => {
    const good = { name: "Margot", number: number(), kind: "phone", width: 384, code: DEV_CODE };
    for (const bad of [
      { ...good, number: "4155550142" },
      { ...good, number: "+1 415 555 0142" },
      { ...good, kind: "printer" },
      { ...good, width: 12 },
      { ...good, width: 384.5 },
      { ...good, name: "" },
      { ...good, name: "x".repeat(33) },
    ]) {
      const r = await call("/api/v1/machines", { method: "POST", body: bad });
      expect(r.status, JSON.stringify(bad)).toBe(400);
    }
    const r = await call("/api/v1/machines", { method: "POST", body: "[]" });
    expect(r.status).toBe(400);
  });
});

describe("auth", () => {
  it("needs a token to send", async () => {
    const r = await call("/api/v1/faxes", { method: "POST", body: {} });
    expect(r.status).toBe(401);
    const r2 = await call("/api/v1/faxes", { method: "POST", token: "fx_nope", body: {} });
    expect(r2.status).toBe(401);
  });

  it("polls only its own machine", async () => {
    const a = await claim("A");
    const b = await claim("B");
    expect((await call(`/v1/machines/${a.id}/poll`, {})).status).toBe(401);
    expect((await call(`/v1/machines/${a.id}/poll`, { token: b.token })).status).toBe(403);
    expect((await call(`/v1/machines/${a.id}/journal`, { token: b.token })).status).toBe(403);
  });

  it("answers unknown paths and methods", async () => {
    expect((await call("/api/v1/nothing")).status).toBe(404);
    expect((await call("/api/v1/machines")).status).toBe(405);
  });
});
