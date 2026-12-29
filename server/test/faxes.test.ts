import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { expireHeld } from "../src/index";
import { HOLD_MS } from "../src/store";
import { call, claim, number, poll, send } from "./helpers";

const HTML = '<article data-form="stamp" data-checks="reply"><h1>Noodles</h1><p>Thursday at 12:30?</p></article>';

async function report(s: { token: string }, faxId: string) {
  const r = await call(`/api/v1/faxes/${faxId}/report`, { token: s.token });
  expect(r.status).toBe(200);
  return (await r.json()) as { ref: string; transmissions: Record<string, unknown>[] };
}

// Nothing about the fax is left in D1 but its ID and reference number.
async function expectForgotten(faxId: string) {
  const rows = await env.DB.batch([
    env.DB.prepare("SELECT COUNT(*) AS n FROM faxes WHERE id = ?").bind(faxId),
    env.DB.prepare("SELECT COUNT(*) AS n FROM transmissions WHERE fax_id = ?").bind(faxId),
    env.DB.prepare("SELECT COUNT(*) AS n FROM fax_photos WHERE fax_id = ?").bind(faxId),
  ]);
  expect(rows.map((r) => (r.results[0] as { n: number }).n)).toEqual([0, 0, 0]);
  expect(await env.DB.prepare("SELECT * FROM fax_ids WHERE id = ?").bind(faxId).first()).toMatchObject({ id: faxId });
}

describe("sending and receiving", () => {
  it("registers two machines, sends, polls, prints, and deletes the fax", async () => {
    const margot = await claim(
      "Margot",
      "+15105550188".replace("0188", String(1000 + Math.floor(Math.random() * 8999))),
    );
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    expect(sent.status).toBe(201);
    expect(sent.body.ref).toMatch(/^FX-\d{6}$/);
    const tx = sent.body.transmissions as { id: string; to: string }[];
    expect(tx).toHaveLength(1);
    expect(tx[0]?.to).toBe(nicholas.number);
    expect(sent.body.recipients).toEqual([{ to: nicholas.number, status: 201 }]);
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).not.toBeNull();

    const r = await poll(nicholas);
    expect(r.status).toBe(200);
    const t = (await r.json()) as Record<string, unknown>;
    expect(t.id).toBe(tx[0]?.id);
    expect(t.ref).toBe(sent.body.ref);
    expect(t.html).toBe(HTML);
    expect(t.photos).toBe(0);
    expect(t.from).toEqual({
      name: "MARGOT",
      number: `${margot.number.slice(0, 4)}****${margot.number.slice(-4)}`,
      handle: margot.handle,
    });
    expect((t.to as { name: string }).name).toBe("NICHOLAS");
    expect(typeof t.date).toBe("string");

    expect((await poll(margot)).status).toBe(204);

    const p = await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: nicholas.token });
    expect(p.status).toBe(204);
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).toBeNull();
    // Once printed everywhere the fax is deleted: no report, no journal entry.
    await expectForgotten(sent.id);
    expect((await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: nicholas.token })).status).toBe(
      404,
    );
    expect((await poll(nicholas)).status).toBe(204);
    expect((await call(`/api/v1/faxes/${sent.id}/report`, { token: margot.token })).status).toBe(404);
    const j = await call(`/v1/machines/${nicholas.id}/journal`, { token: nicholas.token });
    expect(((await j.json()) as { transmissions: unknown[] }).transmissions).toEqual([]);
  });

  it("reports a transmission while the fax is held, without its text", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    const t = (await (await poll(nicholas)).json()) as { id: string };
    const rep = await report(margot, sent.id);
    expect(rep.transmissions[0]).toMatchObject({ to: nicholas.number, state: "sent", result: null, attempts: 1 });
    expect(typeof rep.transmissions[0]?.start).toBe("string");
    const j = await call(`/v1/machines/${nicholas.id}/journal`, { token: nicholas.token });
    const journal = (await j.json()) as { transmissions: Record<string, unknown>[] };
    expect(journal.transmissions[0]).toMatchObject({ id: t.id, result: null, from: { name: "MARGOT" } });
    expect(JSON.stringify(journal)).not.toContain("Noodles");
  });

  it("holds a fax to an unclaimed number for whoever claims it", async () => {
    const margot = await claim("Margot");
    const later = number();
    const sent = await send(margot, [later], HTML);
    expect(sent.status).toBe(201);
    expect(sent.body.recipients).toEqual([{ to: later, status: 202 }]);
    expect(sent.body.transmissions).toEqual([]);
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).not.toBeNull();
    const before = (await (await call(`/api/v1/faxes/${sent.id}/report`, { token: margot.token })).json()) as Record<
      string,
      unknown
    >;
    expect(before).toMatchObject({ pending: [{ to: later }], transmissions: [] });

    // The cron leaves it alone within the hold.
    await expireHeld(env);
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).not.toBeNull();

    const phone = await claim("Later", later);
    const r = await poll(phone);
    expect(r.status).toBe(200);
    const t = (await r.json()) as { id: string; ref: string; html: string; from: { name: string } };
    expect(t).toMatchObject({ ref: sent.body.ref, html: HTML, from: { name: "MARGOT" } });
    const after = await report(margot, sent.id);
    expect(after).toMatchObject({ pending: [], transmissions: [{ id: t.id, to: later, state: "sent" }] });

    // A second machine on the number gets it from the transmission, not the pending row.
    const printer = await claim("Later printer", later, phone.token);
    expect((await poll(printer)).status).toBe(200);
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM pending WHERE fax_id = ?").bind(sent.id).first()).toEqual({
      n: 0,
    });
  });

  it("holds a fax for an unclaimed email address", async () => {
    const margot = await claim("Margot");
    const later = `later${Math.floor(Math.random() * 1e9)}@example.com`;
    const sent = await send(margot, [later.toUpperCase()], HTML);
    expect(sent.status).toBe(201);
    expect(sent.body.recipients).toEqual([{ to: later, status: 202 }]);
    const mail = await claim("Mail", later);
    expect((await poll(mail)).status).toBe(200);
  });

  it("deletes a fax once printed by the claimed recipients and by an address claimed later", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const later = number();
    const sent = await send(margot, [nicholas.number, later], HTML);
    expect(sent.status).toBe(201);
    expect(sent.body.recipients).toEqual([
      { to: nicholas.number, status: 201 },
      { to: later, status: 202 },
    ]);
    expect(sent.body.transmissions).toHaveLength(1);
    const a = (await (await poll(nicholas)).json()) as { id: string };
    await call(`/v1/transmissions/${a.id}/printed`, { method: "POST", token: nicholas.token });
    // Still held for the unclaimed address.
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).not.toBeNull();
    const phone = await claim("Later", later);
    const b = (await (await poll(phone)).json()) as { id: string };
    await call(`/v1/transmissions/${b.id}/printed`, { method: "POST", token: phone.token });
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).toBeNull();
    await expectForgotten(sent.id);
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM pending WHERE fax_id = ?").bind(sent.id).first()).toEqual({
      n: 0,
    });
  });

  it("stops holding a fax for an unclaimed number after 99 hours, and deletes it", async () => {
    const margot = await claim("Margot");
    const later = number();
    const sent = await send(margot, [later], HTML);
    await expireHeld(env, Date.now() + HOLD_MS - 60 * 60 * 1000);
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).not.toBeNull();
    await expireHeld(env, Date.now() + HOLD_MS + 1000);
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).toBeNull();
    // Past the hold its ID is forgotten too, in the same run.
    const left = await env.DB.batch([
      env.DB.prepare("SELECT COUNT(*) AS n FROM faxes WHERE id = ?").bind(sent.id),
      env.DB.prepare("SELECT COUNT(*) AS n FROM pending WHERE fax_id = ?").bind(sent.id),
      env.DB.prepare("SELECT COUNT(*) AS n FROM fax_ids WHERE id = ?").bind(sent.id),
    ]);
    expect(left.map((r) => (r.results[0] as { n: number }).n)).toEqual([0, 0, 0]);
    expect((await call(`/api/v1/faxes/${sent.id}/report`, { token: margot.token })).status).toBe(404);
    const phone = await claim("Later", later);
    expect((await poll(phone)).status).toBe(204);
  });

  it("does not give a machine claimed after the hold a fax the cron has not reached yet", async () => {
    const margot = await claim("Margot");
    const later = number();
    const sent = await send(margot, [later], HTML);
    const old = Date.now() - HOLD_MS - 1000;
    await env.DB.batch([
      env.DB.prepare("UPDATE faxes SET created = ? WHERE id = ?").bind(old, sent.id),
      env.DB.prepare("UPDATE pending SET created = ? WHERE fax_id = ?").bind(old, sent.id),
    ]);
    const phone = await claim("Later", later);
    expect((await poll(phone)).status).toBe(204);
  });

  it("is idempotent on the client's fax id for a fax held for an unclaimed number", async () => {
    const margot = await claim("Margot");
    const later = number();
    const id = crypto.randomUUID();
    const first = await send(margot, [later], HTML, [], id);
    const again = await send(margot, [later], HTML, [], id);
    expect(first.status).toBe(201);
    expect(again.status).toBe(200);
    expect(again.body).toMatchObject({ id, ref: first.body.ref, transmissions: [] });
    const n = await env.DB.prepare("SELECT COUNT(*) AS n FROM pending WHERE fax_id = ?").bind(id).first();
    expect(n).toEqual({ n: 1 });
  });

  it("sends one transmission to each machine on a number, and keeps content until both are done", async () => {
    const margot = await claim("Margot");
    const phone = await claim("Nicholas");
    const printer = await claim("Nicholas printer", phone.number, phone.token);
    const sent = await send(margot, [phone.number], HTML);
    // One recipient, however many machines.
    expect(sent.body.transmissions).toHaveLength(1);
    const a = (await (await poll(phone)).json()) as { id: string };
    const b = (await (await poll(printer)).json()) as { id: string };
    expect(a.id).not.toBe(b.id);
    await call(`/v1/transmissions/${a.id}/printed`, { method: "POST", token: phone.token });
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).not.toBeNull();
    // A machine cannot confirm another machine's transmission.
    expect((await call(`/v1/transmissions/${b.id}/printed`, { method: "POST", token: phone.token })).status).toBe(404);
    await call(`/v1/transmissions/${b.id}/printed`, { method: "POST", token: printer.token });
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).toBeNull();
  });

  it("offers a failed transmission again with no limit on attempts", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    for (let i = 1; i <= 5; i++) {
      const r = await poll(nicholas);
      expect(r.status, `attempt ${i}`).toBe(200);
      const t = (await r.json()) as { id: string };
      const f = await call(`/v1/transmissions/${t.id}/failed`, {
        method: "POST",
        token: nicholas.token,
        body: { reason: "paper out" },
      });
      expect(f.status).toBe(204);
    }
    const r = await poll(nicholas);
    expect(r.status).toBe(200);
    const t = (await r.json()) as { id: string };
    expect((await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: nicholas.token })).status).toBe(
      204,
    );
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).toBeNull();
    await expectForgotten(sent.id);
  });

  it("offers an unconfirmed transmission again on every poll, and keeps it", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    const ids = [];
    for (let i = 0; i < 5; i++) ids.push(((await (await poll(nicholas)).json()) as { id: string }).id);
    expect(new Set(ids).size).toBe(1);
    const rep = await report(margot, sent.id);
    expect(rep.transmissions[0]).toMatchObject({ state: "sent", result: null, attempts: 5 });
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).not.toBeNull();
  });

  it("keeps a machine's own failure text from the sender", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    const t = (await (await poll(nicholas)).json()) as { id: string };
    const failed = await call(`/v1/transmissions/${t.id}/failed`, {
      method: "POST",
      token: nicholas.token,
      body: { reason: "no printer at kitchen" },
    });
    expect(failed.ok).toBe(true);
    const row = await env.DB.prepare("SELECT reason FROM transmissions WHERE id = ?").bind(t.id).first();
    expect(row).toEqual({ reason: "no printer at kitchen" });
    const rep = await report(margot, sent.id);
    expect(rep.transmissions[0]).toMatchObject({ state: "queued", result: null, reason: null });
    expect(JSON.stringify(rep)).not.toContain("kitchen");
  });

  it("puts a transmission that fails at the back of the queue", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const first = await send(margot, [nicholas.number], HTML);
    const second = await send(margot, [nicholas.number], HTML);
    const a = (await (await poll(nicholas)).json()) as { id: string };
    expect(a.id).toBe((first.body.transmissions as { id: string }[])[0]?.id);
    // Not confirmed: the next poll hands out the second fax, not the first again.
    const b = (await (await poll(nicholas)).json()) as { id: string };
    expect(b.id).toBe((second.body.transmissions as { id: string }[])[0]?.id);
    await call(`/v1/transmissions/${b.id}/printed`, { method: "POST", token: nicholas.token });
    const c = (await (await poll(nicholas)).json()) as { id: string };
    expect(c.id).toBe(a.id);
  });

  it("gives a machine claimed later the faxes still held for its number", async () => {
    const margot = await claim("Margot");
    const oldPhone = await claim("Nicholas");
    const sent = await send(margot, [oldPhone.number], HTML);
    // The old machine takes it and never confirms.
    expect((await poll(oldPhone)).status).toBe(200);
    const newPhone = await claim("Nicholas", oldPhone.number);
    const r = await poll(newPhone);
    expect(r.status).toBe(200);
    const t = (await r.json()) as { id: string; html: string };
    expect(t.html).toBe(HTML);
    await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: newPhone.token });
    const rep = await report(margot, sent.id);
    // Delivered to one machine is delivered, and the other is not told of.
    expect(rep.transmissions).toHaveLength(1);
    expect(rep.transmissions[0]).toMatchObject({ state: "done", result: "OK" });
    // The old machine's copy is still held for it.
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).not.toBeNull();
  });

  it("gives a machine claimed later nothing that has printed everywhere", async () => {
    const margot = await claim("Margot");
    const phone = await claim("Nicholas");
    await send(margot, [phone.number], HTML);
    const t = (await (await poll(phone)).json()) as { id: string };
    await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: phone.token });
    const second = await claim("Nicholas", phone.number);
    expect((await poll(second)).status).toBe(204);
  });

  it("ends a fax held 99 hours as FAIL expired, deletes it and stale photos", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(margot, [nicholas.number], HTML);
    expect((await poll(nicholas)).status).toBe(200);
    const photoId = crypto.randomUUID();
    const put = await call(`/api/v1/photos/${photoId}`, {
      method: "PUT",
      token: margot.token,
      body: new Uint8Array([0xff, 0xd8, 0xff]),
      headers: { "content-type": "image/jpeg" },
    });
    expect(put.status).toBe(201);

    // Not yet: an hour short of 99.
    await expireHeld(env, Date.now() + HOLD_MS - 60 * 60 * 1000);
    expect((await report(margot, sent.id)).transmissions[0]).toMatchObject({ state: "sent" });

    await expireHeld(env, Date.now() + HOLD_MS + 1000);
    // Past the hold, even its ID is forgotten: a retry that late is not expected.
    expect((await call(`/api/v1/faxes/${sent.id}/report`, { token: margot.token })).status).toBe(404);
    for (const [table, column] of [
      ["faxes", "id"],
      ["transmissions", "fax_id"],
      ["fax_ids", "id"],
    ]) {
      const n = await env.DB.prepare(`SELECT COUNT(*) AS n FROM ${table} WHERE ${column} = ?`).bind(sent.id).first("n");
      expect(n, table).toBe(0);
    }
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM photos WHERE id = ?").bind(photoId).first("n")).toBe(0);
    expect(await env.CONTENT.head(`faxes/${sent.id}.html`)).toBeNull();
    expect(await env.CONTENT.head(`photos/${photoId}`)).toBeNull();
    expect((await poll(nicholas)).status).toBe(204);
    // A machine claimed now gets nothing from it.
    expect((await poll(await claim("Nicholas", nicholas.number))).status).toBe(204);
  });

  it("answers a long poll when a fax arrives", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const started = Date.now();
    const waiting = poll(nicholas, 10);
    await new Promise((r) => setTimeout(r, 300));
    await send(margot, [nicholas.number], HTML);
    const r = await waiting;
    expect(r.status).toBe(200);
    expect(Date.now() - started).toBeLessThan(5000);
  });

  it("returns 204 when a long poll times out", async () => {
    const nicholas = await claim("Nicholas");
    const started = Date.now();
    const r = await poll(nicholas, 1);
    expect(r.status).toBe(204);
    expect(Date.now() - started).toBeGreaterThanOrEqual(900);
  });

  it("is idempotent on the client's fax id", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const id = crypto.randomUUID();
    const one = await send(margot, [nicholas.number], HTML, [], id);
    const two = await send(margot, [nicholas.number], HTML, [], id);
    expect(one.status).toBe(201);
    expect(two.status).toBe(200);
    expect(two.body.transmissions).toEqual(one.body.transmissions);
    const other = await claim("Other");
    expect((await send(other, [nicholas.number], HTML, [], id)).status).toBe(409);
  });

  it("does not send a fax again when a retry arrives after it was deleted", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const id = crypto.randomUUID();
    const one = await send(margot, [nicholas.number], HTML, [], id);
    const t = (await (await poll(nicholas)).json()) as { id: string };
    await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: nicholas.token });
    const two = await send(margot, [nicholas.number], HTML, [], id);
    expect(two.status).toBe(200);
    expect(two.body).toEqual({ id, ref: one.body.ref, transmissions: [] });
    expect((await poll(nicholas)).status).toBe(204);
  });

  it("filters the payload and rejects one over 16 KB", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const sent = await send(
      margot,
      [nicholas.number],
      '<article><p onclick="x()">hi<script>alert(1)</script></p></article>',
    );
    expect(sent.status).toBe(201);
    const t = (await (await poll(nicholas)).json()) as { html: string };
    expect(t.html).toBe("<article><p>hi</p></article>");
    const big = await send(margot, [nicholas.number], `<article><p>${"x".repeat(17000)}</p></article>`);
    expect(big.status).toBe(413);
  });

  it("carries a forwarded fax and limits each article, not the sum", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    // An article of exactly `size` bytes.
    const sized = (size: number, attrs = "") => {
      const empty = `<article${attrs}><p></p></article>`;
      return empty.replace("<p>", `<p>${"x".repeat(size - empty.length)}`);
    };
    const attached = (size: number) => sized(size, ' data-attached="forward" data-from="INES"');
    // Four articles at the limit: 64 KB together.
    const html = sized(16384) + attached(16384).repeat(3);
    expect((await send(margot, [nicholas.number], html)).status).toBe(201);
    expect(((await (await poll(nicholas)).json()) as { html: string }).html).toBe(html);

    // Any article over its own limit is refused, and a fifth counts with the
    // fourth.
    const refused = [
      sized(16385) + attached(100),
      `<article></article>${attached(100)}${attached(16385)}`,
      `<article></article>${attached(9000).repeat(4)}`,
    ];
    for (const h of refused) {
      const r = await send(margot, [nicholas.number], h);
      expect(r.status).toBe(413);
      expect(r.body.error).toBe("html-too-large");
    }
    // The request itself has a limit, however little is left once filtered.
    const junk = await send(margot, [nicholas.number], `<script>${"x".repeat(256 * 1024)}</script><p>hi</p>`);
    expect(junk.status).toBe(413);
    expect(junk.body.error).toBe("too-large");
  });

  it("carries photos to the recipient and deletes them after printing", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const photoId = crypto.randomUUID();
    const png = new Uint8Array([137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3]);
    const put = await call(`/api/v1/photos/${photoId}`, {
      method: "PUT",
      token: margot.token,
      body: png,
      headers: { "content-type": "image/png" },
    });
    expect(put.status).toBe(201);
    // Someone else cannot attach Margot's photo.
    const other = await claim("Other");
    expect((await send(other, [nicholas.number], HTML, [photoId])).status).toBe(400);

    const sent = await send(margot, [nicholas.number], '<article><img src="photo:0"><img src="photo:1"></article>', [
      photoId,
    ]);
    expect(sent.status).toBe(201);
    const t = (await (await poll(nicholas)).json()) as { id: string; html: string; photos: number };
    expect(t.photos).toBe(1);
    expect(t.html).toBe('<article><img src="photo:0"></article>');
    expect((await call(`/v1/transmissions/${t.id}/photos/0`, { token: margot.token })).status).toBe(404);
    const img = await call(`/v1/transmissions/${t.id}/photos/0`, { token: nicholas.token });
    expect(img.status).toBe(200);
    expect(img.headers.get("content-type")).toBe("image/png");
    expect(new Uint8Array(await img.arrayBuffer())).toEqual(png);
    await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: nicholas.token });
    expect(await env.CONTENT.head(`photos/${photoId}`)).toBeNull();
    expect((await call(`/v1/transmissions/${t.id}/photos/0`, { token: nicholas.token })).status).toBe(404);
    await expectForgotten(sent.id);
  });

  it("marks a fax to the sender's own account as a self send, and no other", async () => {
    const nicholas = await claim("Nicholas");
    // A second machine on the same address: also the sender's account.
    const desk = await claim("Desk", nicholas.number);
    const margot = await claim("Margot");

    const own = await send(nicholas, [nicholas.number], HTML);
    expect(own.status).toBe(201);
    for (const m of [nicholas, desk]) {
      const r = await poll(m);
      expect(r.status).toBe(200);
      const t = (await r.json()) as Record<string, unknown>;
      expect(t.self).toBe(true);
      expect(t.html).toBe(HTML);
    }

    const other = await send(nicholas, [margot.number], HTML);
    expect(other.status).toBe(201);
    const r = await poll(margot);
    expect(r.status).toBe(200);
    expect("self" in ((await r.json()) as Record<string, unknown>)).toBe(false);
  });
});
