import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { address, call, claim, type Machine, poll, send } from "./helpers";

const HTML = "<article><p>Hi</p></article>";

const rename = (token: string | undefined, body: unknown) =>
  call("/api/v1/machines/me", { method: "PATCH", token, body });

describe("renaming a machine", () => {
  it("renames the calling machine, and faxes it sends are headed with the new name", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const r = await rename(margot.token, { name: "  Margot's Kitchen\u0007 " });
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ id: margot.id, name: "Margot's Kitchen" });
    const row = await env.DB.prepare("SELECT name FROM machines WHERE id = ?")
      .bind(margot.id)
      .first<{ name: string }>();
    expect(row?.name).toBe("Margot's Kitchen");

    expect((await send(margot, [nicholas.number], HTML)).status).toBe(201);
    const t = (await (await poll(nicholas)).json()) as { from: { name: string } };
    expect(t.from.name).toBe("MARGOT'S KITCHEN");
  });

  it("renames only the calling machine on a number", async () => {
    const first = await claim("First");
    const second = await claim("Second", first.number, first.token);
    expect((await rename(second.token, { name: "Den" })).status).toBe(200);
    const row = await env.DB.prepare("SELECT name FROM machines WHERE id = ?").bind(first.id).first<{ name: string }>();
    expect(row?.name).toBe("First");
  });

  it("refuses a bad name with 400 bad-name and keeps the old one", async () => {
    const m = await claim("Margot");
    for (const name of ["", "   ", "x".repeat(33), 42, null, undefined]) {
      const r = await rename(m.token, { name });
      expect(r.status).toBe(400);
      expect(await r.json()).toEqual({ error: "bad-name" });
    }
    const row = await env.DB.prepare("SELECT name FROM machines WHERE id = ?").bind(m.id).first<{ name: string }>();
    expect(row?.name).toBe("Margot");
  });

  it("refuses no token, or a token that is no machine's, with 401", async () => {
    for (const token of [undefined, "fx_nope"]) {
      const r = await rename(token, { name: "Margot" });
      expect(r.status).toBe(401);
      expect(await r.json()).toEqual({ error: "unauthorized" });
    }
  });

  it("answers 405 for other methods", async () => {
    const m = await claim("Margot");
    expect((await call("/api/v1/machines/me", { method: "GET", token: m.token })).status).toBe(405);
  });

  it("lets the review account rename its own machine", async () => {
    const r = await call("/api/v1/machines", {
      method: "POST",
      body: { name: "Reviewer", number: "arfct.test@gmail.com", kind: "phone", width: 384 },
      headers: { "cf-connecting-ip": address() },
    });
    expect(r.status).toBe(201);
    const m = (await r.json()) as Machine;
    const res = await rename(m.token, { name: "Review Desk" });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ id: m.id, name: "Review Desk" });
  });
});
