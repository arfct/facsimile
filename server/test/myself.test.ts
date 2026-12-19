import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { call, claim, poll } from "./helpers";

// MYSELF (docs/plans/2026-12-19-print-to-myself.md): the account's machines,
// and a fax to one of them alone.
const HTML = "<article><p>Shopping list</p></article>";

async function machines(m: { token: string }) {
  const r = await call("/api/v1/account/machines", { token: m.token });
  expect(r.status).toBe(200);
  return ((await r.json()) as { machines: { id: string; name: string; kind: string; number: string }[] }).machines;
}

function sendTo(from: { token: string }, to: string[], machineIds?: unknown) {
  return call("/api/v1/faxes", {
    method: "POST",
    token: from.token,
    body: {
      id: crypto.randomUUID(),
      to,
      html: HTML,
      photos: [],
      ...(machineIds !== undefined ? { machines: machineIds } : {}),
    },
  });
}

describe("myself", () => {
  it("lists the account's other machines, not the caller's or anyone else's", async () => {
    const phone = await claim("Phone");
    const desk = await claim("Desk", phone.number);
    await claim("Stranger");
    const list = await machines(phone);
    expect(list.map((m) => m.id)).toEqual([desk.id]);
    expect(list[0]).toMatchObject({ name: "Desk", kind: "phone", number: phone.number });
  });

  it("leaves out a machine not seen for 30 days", async () => {
    const phone = await claim("Phone");
    const old = await claim("Old", phone.number);
    const long = Date.now() - 31 * 24 * 3600 * 1000;
    await env.DB.prepare("UPDATE machines SET created = ?, seen = ? WHERE id = ?").bind(long, long, old.id).run();
    expect(await machines(phone)).toEqual([]);
    // Polling brings it back.
    await env.DB.prepare("UPDATE machines SET seen = NULL WHERE id = ?").bind(old.id).run();
    await poll(old);
    expect((await machines(phone)).map((m) => m.id)).toEqual([old.id]);
  });

  it("sends a self fax to the one machine picked, which prints it bare", async () => {
    const phone = await claim("Phone");
    const desk = await claim("Desk", phone.number);
    const r = await sendTo(phone, [phone.number], [desk.id]);
    expect(r.status).toBe(201);
    expect((await poll(phone)).status).toBe(204);
    const got = await poll(desk);
    expect(got.status).toBe(200);
    expect(await got.json()).toMatchObject({ self: true, html: HTML });
  });

  it("refuses machines of another account, and a `to` that is not the sender's", async () => {
    const phone = await claim("Phone");
    const other = await claim("Other");
    expect((await sendTo(phone, [phone.number], [other.id])).status).toBe(400);
    expect((await sendTo(phone, [other.number], [phone.id])).status).toBe(400);
    expect((await sendTo(phone, [phone.number], [])).status).toBe(400);
    expect((await sendTo(phone, [phone.number], "x")).status).toBe(400);
    expect((await poll(other)).status).toBe(204);
  });
});
