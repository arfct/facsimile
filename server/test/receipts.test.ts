import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { jobId, packRows, transmissionId } from "../src/epson";
import { epsonRenderer } from "../src/epson-render";
import { expireHeld } from "../src/index";
import { HOLD_MS } from "../src/store";
import { call, claim, DEV_CODE, type Machine, poll, send } from "./helpers";

// Receipts: viewed and printed, for the sender (docs/plans/2026-12-20-viewed-printed.md).

const HTML = "<article><p>Receipts</p></article>";

interface Receipt {
  to: string;
  delivered: string | null;
  viewed: string | null;
  printed: string | null;
}

async function receipts(s: { token: string }, faxId: string): Promise<{ status: number; list: Receipt[] }> {
  const r = await call(`/api/v1/faxes/${faxId}/receipts`, { token: s.token });
  if (r.status !== 200) return { status: r.status, list: [] };
  const b = (await r.json()) as { id: string; receipts: Receipt[] };
  expect(b.id).toBe(faxId);
  return { status: 200, list: b.receipts };
}

const tell = (m: { token: string }, tid: string, event: unknown) =>
  call(`/v1/transmissions/${tid}/receipt`, { method: "POST", token: m.token, body: { event } });

async function deliver(to: Machine): Promise<string> {
  const t = (await (await poll(to)).json()) as { id: string };
  expect((await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: to.token })).status).toBe(204);
  return t.id;
}

async function claimBridge(phone: Machine, extra: Record<string, unknown> = {}) {
  const r = await call("/api/v1/machines", {
    method: "POST",
    token: phone.token,
    body: { name: "Printer", number: phone.number, kind: "bridge", width: extra.transport ? 576 : 384, ...extra },
  });
  expect(r.status).toBe(201);
  return (await r.json()) as Machine & { epson_id?: string };
}

describe("receipts", () => {
  it("keeps a receipt after the fax is deleted, and records viewed and printed once", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    // Sent, not delivered: the fax exists, no receipt yet.
    expect(await receipts(margot, sent.id)).toEqual({ status: 200, list: [] });
    const tid = await deliver(nicholas);
    // The fax is gone, its receipt is not.
    expect((await call(`/api/v1/faxes/${sent.id}/report`, { token: margot.token })).status).toBe(404);
    const r1 = await receipts(margot, sent.id);
    expect(r1.list).toEqual([{ to: nicholas.number, delivered: expect.any(String), viewed: null, printed: null }]);

    expect((await tell(nicholas, tid, "viewed")).status).toBe(204);
    const viewed = (await receipts(margot, sent.id)).list[0]?.viewed;
    expect(viewed).toEqual(expect.any(String));
    // Again: 204, and the first time is kept.
    await new Promise((r) => setTimeout(r, 5));
    expect((await tell(nicholas, tid, "viewed")).status).toBe(204);
    expect((await receipts(margot, sent.id)).list[0]?.viewed).toBe(viewed);

    expect((await tell(nicholas, tid, "printed")).status).toBe(204);
    const row = await env.DB.prepare("SELECT * FROM receipts WHERE transmission = ?").bind(tid).first();
    expect(row).toMatchObject({ fax_id: sent.id, machine: nicholas.id, to: nicholas.number });
    expect(Object.keys(row ?? {}).sort()).toEqual(
      ["created", "delivered", "fax_id", "machine", "printed", "sender_account", "to", "transmission", "viewed"].sort(),
    );
    expect((await receipts(margot, sent.id)).list[0]?.printed).toEqual(expect.any(String));
  });

  it("refuses an unknown event, another machine, a transmission not delivered and no token", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const other = await claim("Other");
    const sent = await send(margot, [nicholas.number], HTML);
    const t = (await (await poll(nicholas)).json()) as { id: string };
    // Out, not confirmed: no receipt to add to.
    expect((await tell(nicholas, t.id, "viewed")).status).toBe(404);
    await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: nicholas.token });
    expect((await tell(nicholas, t.id, "opened")).status).toBe(400);
    expect((await tell(other, t.id, "viewed")).status).toBe(404);
    expect((await tell(margot, t.id, "printed")).status).toBe(404);
    expect(
      (await call(`/v1/transmissions/${t.id}/receipt`, { method: "POST", body: { event: "viewed" } })).status,
    ).toBe(401);
    expect((await tell(nicholas, crypto.randomUUID(), "viewed")).status).toBe(404);
    // Unchanged by the refusals.
    expect((await receipts(margot, sent.id)).list[0]).toMatchObject({ viewed: null, printed: null });
  });

  it("answers the sender's account only", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    await deliver(nicholas);
    expect((await receipts(nicholas, sent.id)).status).toBe(404);
    expect((await call(`/api/v1/faxes/${sent.id}/receipts`)).status).toBe(401);
    expect((await receipts(margot, crypto.randomUUID())).status).toBe(404);
    // Another machine on Margot's number reads it too.
    const tablet = await claim("Tablet", margot.number, margot.token);
    expect((await receipts(tablet, sent.id)).list).toHaveLength(1);
  });

  it("does not pass the sender's receipts on with an address taken from them", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    await deliver(nicholas);
    await call("/api/v1/account/numbers", {
      method: "POST",
      token: margot.token,
      body: { number: "margot-kept@example.com", code: DEV_CODE },
    });
    const other = await claim("Other");
    const link = await call("/api/v1/account/numbers", {
      method: "POST",
      token: other.token,
      body: { number: margot.number, code: DEV_CODE },
    });
    expect(link.status).toBe(200);
    expect((await receipts(margot, sent.id)).list).toHaveLength(1);
    expect((await receipts(other, sent.id)).list ?? []).toHaveLength(0);
  });

  it("gives one entry per recipient, by what the sender gave", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const second = await claim("Nicholas 2", nicholas.number, nicholas.token);
    const sent = await send(margot, [`~${nicholas.handle}`], HTML);
    await deliver(nicholas);
    const to = (sent.body.transmissions as { to: string }[])[0]?.to;
    expect(to).toMatch(/^~/);
    let r = await receipts(margot, sent.id);
    expect(r.list).toEqual([expect.objectContaining({ to })]);
    const first = r.list[0]?.delivered;
    await deliver(second);
    r = await receipts(margot, sent.id);
    // The second machine changes nothing the sender sees.
    expect(r.list).toHaveLength(1);
    expect(r.list[0]).toMatchObject({ to, delivered: first });
  });

  it("records a Pi's confirmation as delivered and printed", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const pi = await claimBridge(nicholas);
    const sent = await send(margot, [nicholas.number], HTML);
    await deliver(pi);
    const r = await receipts(margot, sent.id);
    expect(r.list).toHaveLength(1);
    expect(r.list[0]?.printed).toEqual(expect.any(String));
    expect(r.list[0]?.printed).toBe(r.list[0]?.delivered);
    // A phone's confirmation after it takes nothing back.
    await deliver(nicholas);
    expect((await receipts(margot, sent.id)).list).toEqual(r.list);
  });

  it("records an Epson printer's success as printed, and a job settled unconfirmed as delivered", async () => {
    const kept = epsonRenderer.current;
    epsonRenderer.current = {
      async render(_env, _t, _p, dots) {
        return packRows(dots, 8, new Array(dots * 8).fill(0));
      },
    };
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const p = await claimBridge(nicholas, { transport: "epson-sdp" });
    const form = (fields: Record<string, string>) =>
      call("/v1/epson", {
        method: "POST",
        headers: { "content-type": "application/x-www-form-urlencoded" },
        body: new TextEncoder().encode(new URLSearchParams({ ID: p.epson_id as string, ...fields }).toString()),
      });
    const handed = async () => {
      const x = await (await form({ ConnectionType: "GetRequest" })).text();
      return transmissionId(/<printjobid>([^<]+)<\/printjobid>/.exec(x)?.[1] ?? "") as string;
    };
    const one = await send(margot, [nicholas.number], HTML);
    const tid = await handed();
    const file = `<?xml version="1.0" encoding="UTF-8"?><PrintResponseInfo Version="2.00"><ePOSPrint><Parameter><devid>local_printer</devid><printjobid>${jobId(tid)}</printjobid></Parameter><PrintResponse><response success="true" code="" status="251658262" battery="0" xmlns="http://www.epson-pos.com/schemas/2011/03/epos-print"></response></PrintResponse></ePOSPrint></PrintResponseInfo>`;
    await form({ ConnectionType: "SetResponse", ResponseFile: file });
    expect((await receipts(margot, one.id)).list[0]?.printed).toEqual(expect.any(String));

    // Out and never answered: settled at the next request, delivered only.
    const two = await send(margot, [nicholas.number], HTML);
    await handed();
    await form({ ConnectionType: "GetRequest" });
    expect((await receipts(margot, two.id)).list[0]).toMatchObject({ delivered: expect.any(String), printed: null });
    epsonRenderer.current = kept;
  });

  it("keeps no receipt for a transmission that fails", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    await expireHeld(env, Date.now() + HOLD_MS + 1000);
    expect((await call(`/api/v1/faxes/${sent.id}/report`, { token: margot.token })).status).toBe(404);
    expect((await receipts(margot, sent.id)).status).toBe(404);
  });

  it("deletes receipts 99 hours after the fax was sent", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    const tid = await deliver(nicholas);
    await expireHeld(env, Date.now() + HOLD_MS - 60 * 60 * 1000);
    expect((await receipts(margot, sent.id)).list).toHaveLength(1);
    await expireHeld(env, Date.now() + HOLD_MS + 1000);
    expect(await env.DB.prepare("SELECT 1 FROM receipts WHERE transmission = ?").bind(tid).first()).toBeNull();
    expect((await receipts(margot, sent.id)).status).toBe(404);
    expect((await tell(nicholas, tid, "viewed")).status).toBe(404);
  });

  it("does not count a receipt past the hold before the cron reaches it", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    const tid = await deliver(nicholas);
    await env.DB.prepare("UPDATE receipts SET created = ? WHERE transmission = ?")
      .bind(Date.now() - HOLD_MS - 1000, tid)
      .run();
    expect((await receipts(margot, sent.id)).status).toBe(404);
    expect((await tell(nicholas, tid, "printed")).status).toBe(404);
  });
});
