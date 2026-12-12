import { describe, expect, it } from "vitest";
import { call, claim, number } from "./helpers";

describe("claiming a number", () => {
  it("returns a station id and a token", async () => {
    const num = number();
    const r = await call("/api/v1/stations", {
      method: "POST",
      body: { name: "Margot", number: num, kind: "phone", width: 384 },
    });
    expect(r.status).toBe(201);
    const b = (await r.json()) as Record<string, unknown>;
    expect(b.id).toMatch(/^[0-9a-f-]{36}$/);
    expect(b.token).toMatch(/^fx_[A-Za-z0-9_-]{43}$/);
    expect(b).toMatchObject({ number: num, name: "Margot", kind: "phone", width: 384 });
  });

  it("refuses a claimed number with 409", async () => {
    const num = number();
    await claim("Margot", num);
    const r = await call("/api/v1/stations", {
      method: "POST",
      body: { name: "Impostor", number: num, kind: "phone", width: 384 },
    });
    expect(r.status).toBe(409);
    expect(await r.json()).toEqual({ error: "number-claimed" });
  });

  it("refuses a claimed number with another number's token", async () => {
    const num = number();
    await claim("Margot", num);
    const other = await claim("Nicholas");
    const r = await call("/api/v1/stations", {
      method: "POST",
      token: other.token,
      body: { name: "Impostor", number: num, kind: "phone", width: 384 },
    });
    expect(r.status).toBe(409);
  });

  it("adds a second station with the number's token", async () => {
    const num = number();
    const first = await claim("Margot", num);
    const r = await call("/api/v1/stations", {
      method: "POST",
      token: first.token,
      body: { name: "Margot printer", number: num, kind: "bridge", width: 576 },
    });
    expect(r.status).toBe(201);
    const second = (await r.json()) as { id: string; token: string };
    expect(second.id).not.toBe(first.id);
    expect(second.token).not.toBe(first.token);
    // The second station's token works on its own.
    const j = await call(`/v1/stations/${second.id}/journal`, { token: second.token });
    expect(j.status).toBe(200);
  });

  it("rejects bad input", async () => {
    const good = { name: "Margot", number: number(), kind: "phone", width: 384 };
    for (const bad of [
      { ...good, number: "4155550142" },
      { ...good, number: "+1 415 555 0142" },
      { ...good, kind: "printer" },
      { ...good, width: 12 },
      { ...good, width: 384.5 },
      { ...good, name: "" },
      { ...good, name: "x".repeat(33) },
    ]) {
      const r = await call("/api/v1/stations", { method: "POST", body: bad });
      expect(r.status, JSON.stringify(bad)).toBe(400);
    }
    const r = await call("/api/v1/stations", { method: "POST", body: "[]" });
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

  it("polls only its own station", async () => {
    const a = await claim("A");
    const b = await claim("B");
    expect((await call(`/v1/stations/${a.id}/poll`, {})).status).toBe(401);
    expect((await call(`/v1/stations/${a.id}/poll`, { token: b.token })).status).toBe(403);
    expect((await call(`/v1/stations/${a.id}/journal`, { token: b.token })).status).toBe(403);
  });

  it("answers unknown paths and methods", async () => {
    expect((await call("/api/v1/nothing")).status).toBe(404);
    expect((await call("/api/v1/stations")).status).toBe(405);
  });
});
