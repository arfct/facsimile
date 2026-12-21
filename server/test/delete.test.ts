import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { call, claim, type Machine, number, poll, send } from "./helpers";

// Deleting a sent fax (docs/plans/2026-12-21-print-and-delete.md).

const HTML = "<article><p>Delete</p></article>";

const del = (m: { token?: string }, faxId: string) =>
  call(`/api/v1/faxes/${faxId}`, { method: "DELETE", token: m.token });

async function rows(faxId: string) {
  const [t, p, f] = await env.DB.batch([
    env.DB.prepare("SELECT COUNT(*) AS n FROM transmissions WHERE fax_id = ?").bind(faxId),
    env.DB.prepare("SELECT COUNT(*) AS n FROM pending WHERE fax_id = ?").bind(faxId),
    env.DB.prepare("SELECT COUNT(*) AS n FROM faxes WHERE id = ?").bind(faxId),
  ]);
  const n = (r: D1Result | undefined) => (r?.results[0] as { n: number } | undefined)?.n;
  return { transmissions: n(t), pending: n(p), faxes: n(f) };
}

async function deliver(to: Machine): Promise<string> {
  const t = (await (await poll(to)).json()) as { id: string };
  expect((await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: to.token })).status).toBe(204);
  return t.id;
}

describe("DELETE /api/v1/faxes/{id}", () => {
  it("cancels what is queued and held, and deletes the fax", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const later = number();
    const sent = await send(margot, [nicholas.number, later], HTML);
    expect(sent.status).toBe(201);
    expect(await rows(sent.id)).toEqual({ transmissions: 1, pending: 1, faxes: 1 });

    const r = await del(margot, sent.id);
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ deleted: 2, out: 0 });
    // Nothing is offered, nothing is held, nothing is kept.
    expect((await poll(nicholas)).status).toBe(204);
    expect(await rows(sent.id)).toEqual({ transmissions: 0, pending: 0, faxes: 0 });
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).toBeNull();
    expect((await call(`/api/v1/faxes/${sent.id}/report`, { token: margot.token })).status).toBe(404);
    // A machine claimed on the held address later gets nothing.
    const claimed = await claim("Later", later);
    expect((await poll(claimed)).status).toBe(204);
    // Already gone.
    expect((await del(margot, sent.id)).status).toBe(404);
  });

  it("leaves a transmission already out to finish as it would", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    const t = (await (await poll(nicholas)).json()) as { id: string };

    const r = await del(margot, sent.id);
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ deleted: 0, out: 1 });
    // The machine has it: the content stays until it is confirmed.
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).not.toBeNull();
    expect((await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: nicholas.token })).status).toBe(
      204,
    );
    expect(await rows(sent.id)).toEqual({ transmissions: 0, pending: 0, faxes: 0 });
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).toBeNull();
  });

  it("cancels one machine's queued copy and leaves another's out", async () => {
    const margot = await claim("Margot");
    const phone = await claim("Phone");
    const tablet = await claim("Tablet", phone.number);
    const sent = await send(margot, [phone.number], HTML);
    expect((await poll(phone)).status).toBe(200);

    const r = await del(margot, sent.id);
    expect(await r.json()).toEqual({ deleted: 1, out: 1 });
    expect((await poll(tablet)).status).toBe(204);
    const report = (await (await call(`/api/v1/faxes/${sent.id}/report`, { token: margot.token })).json()) as {
      transmissions: { state: string; result: string | null; reason: string | null }[];
    };
    expect(report.transmissions).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ state: "done", result: "FAIL", reason: "deleted" }),
        expect.objectContaining({ state: "sent" }),
      ]),
    );
  });

  it("deletes the receipts of a fax already delivered", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    await deliver(nicholas);
    expect((await call(`/api/v1/faxes/${sent.id}/receipts`, { token: margot.token })).status).toBe(200);

    const r = await del(margot, sent.id);
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ deleted: 0, out: 0 });
    expect((await call(`/api/v1/faxes/${sent.id}/receipts`, { token: margot.token })).status).toBe(404);
    expect((await del(margot, sent.id)).status).toBe(404);
  });

  it("is any machine of the sending account's, and nobody else's", async () => {
    const margot = await claim("Margot");
    const margotsTablet = await claim("Tablet", margot.number);
    const nicholas = await claim("Nicholas");
    const other = await claim("Other");
    const sent = await send(margot, [nicholas.number], HTML);

    expect((await del({}, sent.id)).status).toBe(401);
    expect((await del(other, sent.id)).status).toBe(404);
    expect((await del(nicholas, sent.id)).status).toBe(404);
    expect(await rows(sent.id)).toEqual({ transmissions: 1, pending: 0, faxes: 1 });
    expect((await del(other, crypto.randomUUID())).status).toBe(404);

    const r = await del(margotsTablet, sent.id);
    expect(await r.json()).toEqual({ deleted: 1, out: 0 });
  });
});
