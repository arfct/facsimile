import { env, SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { expireHeld } from "../src/index";
import { HOLD_MS } from "../src/store";
import { call, claim, type Machine, number, poll } from "./helpers";

// Faxes in iMessages: docs/plans/2027-01-01-messages-faxes.md.

const HTML = "<article><p>Saturday, 7pm.</p></article>";
const PNG = Uint8Array.from(
  atob("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="),
  (c) => c.charCodeAt(0),
);

let made = 0;
const newSecret = () => `${String(++made).padStart(4, "0")}${"s".repeat(39)}`;

interface Linked {
  id: string;
  secret: string;
}

async function sendLinked(from: Machine, prints = 1, extra: Record<string, unknown> = {}): Promise<Linked> {
  const fax = { id: crypto.randomUUID(), secret: newSecret() };
  const r = await call("/api/v1/faxes", {
    method: "POST",
    token: from.token,
    body: { id: fax.id, html: HTML, photos: [], link: { secret: fax.secret, prints }, ...extra },
  });
  expect(r.status).toBe(201);
  expect(await r.json()).toMatchObject({ id: fax.id, recipients: [{ to: "MESSAGES", status: 202 }] });
  return fax;
}

const link = (fax: Linked, who?: Machine, method = "GET", path = "") =>
  call(`/api/v1/faxes/${fax.id}/link${path}`, {
    method,
    token: who?.token,
    headers: { "facsimile-secret": fax.secret },
  });
const print = (fax: Linked, who: Machine) => link(fax, who, "POST");

async function deliver(to: Machine): Promise<Record<string, unknown> & { id: string }> {
  const r = await poll(to);
  expect(r.status).toBe(200);
  const t = (await r.json()) as Record<string, unknown> & { id: string };
  expect((await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: to.token })).status).toBe(204);
  return t;
}

const stored = async (fax: Linked) =>
  (await env.DB.prepare("SELECT 1 FROM faxes WHERE id = ?").bind(fax.id).first()) !== null;

describe("a fax in a message", () => {
  it("is read with the secret alone, and by nobody without it", async () => {
    const fax = await sendLinked(await claim("Margot"));
    const r = await link(fax);
    expect(r.headers.get("cache-control")).toBe("no-store");
    expect(await r.json()).toMatchObject({
      claim: null,
      receipt: null,
      left: 1,
      fax: { from: { name: "MARGOT" }, html: HTML, photos: 0 },
    });
    expect((await call(`/api/v1/faxes/${fax.id}/link`)).status).toBe(404);
    expect((await link({ ...fax, secret: newSecret() })).status).toBe(404);
    const row = await env.DB.prepare("SELECT secret_hash FROM fax_links WHERE fax_id = ?").bind(fax.id).first();
    expect(JSON.stringify(row)).not.toContain(fax.secret);
  });

  it("prints on every machine of whoever presses PRINT, and tells the sender how far it got and not who", async () => {
    const margot = await claim("Margot");
    const ines = await claim("Ines");
    const pad = await claim("Ines", ines.number);
    const fax = await sendLinked(margot);
    expect(await (await link(fax, margot)).json()).toMatchObject({ receipt: "waiting", claim: null });

    const claimed = await print(fax, ines);
    expect(claimed.status).toBe(201);
    expect(await claimed.json()).toMatchObject({ claim: "waiting", left: 0, receipt: null });
    expect((await print(fax, pad)).status).toBe(200);

    const report = await call(`/api/v1/faxes/${fax.id}/report`, { token: margot.token });
    const said = await report.text();
    expect(JSON.parse(said).transmissions).toMatchObject([{ to: "MESSAGES" }]);

    const t = await deliver(ines);
    expect(t).toMatchObject({ from: { name: "MARGOT" }, to: { name: "INES" }, html: HTML });
    expect(t).not.toHaveProperty("self");
    expect(await (await link(fax, ines)).json()).toMatchObject({ claim: "delivered" });
    expect(await (await link(fax, margot)).json()).toMatchObject({ receipt: "delivered" });
    await call(`/v1/transmissions/${t.id}/receipt`, {
      method: "POST",
      token: ines.token,
      body: { event: "viewed" },
    });
    expect(await (await link(fax, margot)).json()).toMatchObject({ receipt: "viewed" });

    const receipts = await (await call(`/api/v1/faxes/${fax.id}/receipts`, { token: margot.token })).text();
    expect(JSON.parse(receipts).receipts).toMatchObject([{ to: "MESSAGES" }]);
    for (const s of [said, receipts]) {
      expect(s).not.toContain(ines.number);
      expect(s).not.toContain(ines.handle);
    }
  });

  it("is deleted once everyone who may has printed it, and still says what became of it", async () => {
    const margot = await claim("Margot");
    const [ines, josh, mike] = [await claim("Ines"), await claim("Josh"), await claim("Mike")];
    const fax = await sendLinked(margot, 2);
    await print(fax, ines);
    await deliver(ines);
    expect(await stored(fax)).toBe(true);
    expect((await print(fax, josh)).status).toBe(201);
    expect((await print(fax, mike)).status).toBe(409);
    await deliver(josh);
    expect(await stored(fax)).toBe(false);
    expect(await env.CONTENT.get(`faxes/${fax.id}.html`)).toBeNull();
    expect(await (await link(fax, ines)).json()).toMatchObject({ claim: "delivered", left: 0, fax: null });
    expect(await (await link(fax, margot)).json()).toMatchObject({ receipt: "delivered", fax: null });
    expect((await print(fax, mike)).status).toBe(409);
  });

  it("gives the last print to one of two phones asking at once", async () => {
    const fax = await sendLinked(await claim("Margot"));
    const all = await Promise.all([await claim("A"), await claim("B"), await claim("C")].map((m) => print(fax, m)));
    expect(all.map((r) => r.status).sort()).toEqual([201, 409, 409]);
  });

  it("gives its photos to whoever holds the secret", async () => {
    const margot = await claim("Margot");
    const photo = crypto.randomUUID();
    await call(`/api/v1/photos/${photo}`, {
      method: "PUT",
      token: margot.token,
      body: PNG,
      headers: { "content-type": "image/png" },
    });
    const fax = await sendLinked(margot, 1, {
      html: '<article><img src="photo:0"></article>',
      photos: [photo],
    });
    const r = await link(fax, undefined, "GET", "/photos/0");
    expect(r.headers.get("content-type")).toBe("image/png");
    expect(new Uint8Array(await r.arrayBuffer())).toEqual(PNG);
    expect((await link(fax, undefined, "GET", "/photos/1")).status).toBe(404);
    expect((await link({ ...fax, secret: newSecret() }, undefined, "GET", "/photos/0")).status).toBe(404);
  });

  it("is taken back by its sender", async () => {
    const margot = await claim("Margot");
    const fax = await sendLinked(margot);
    const r = await call(`/api/v1/faxes/${fax.id}`, { method: "DELETE", token: margot.token });
    expect(await r.json()).toEqual({ deleted: 1, out: 0 });
    expect(await stored(fax)).toBe(false);
    expect((await link(fax)).status).toBe(404);
  });

  it("names nobody in a receipt written after it was taken back", async () => {
    const margot = await claim("Margot");
    const ines = await claim("Ines");
    const fax = await sendLinked(margot);
    await print(fax, ines);
    const t = (await (await poll(ines)).json()) as { id: string };
    const r = await call(`/api/v1/faxes/${fax.id}`, { method: "DELETE", token: margot.token });
    expect(await r.json()).toEqual({ deleted: 0, out: 1 });
    await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: ines.token });
    const row = await env.DB.prepare('SELECT "to" FROM receipts WHERE fax_id = ?').bind(fax.id).first();
    expect(row).toEqual({ to: "MESSAGES" });
  });

  it("ends after 99 hours, printed or not", async () => {
    const margot = await claim("Margot");
    const fax = await sendLinked(margot, 2);
    await print(fax, await claim("Ines"));
    await expireHeld(env, Date.now() + HOLD_MS - 60_000);
    expect(await stored(fax)).toBe(true);
    await expireHeld(env, Date.now() + HOLD_MS + 60_000);
    expect(await stored(fax)).toBe(false);
    expect((await link(fax)).status).toBe(404);
    for (const table of ["fax_links", "link_claims"]) {
      const n = await env.DB.prepare(`SELECT COUNT(*) AS n FROM ${table} WHERE fax_id = ?`).bind(fax.id).first();
      expect(n).toEqual({ n: 0 });
    }
  });

  it("answers a retried send as the same fax", async () => {
    const margot = await claim("Margot");
    const fax = await sendLinked(margot);
    const r = await call("/api/v1/faxes", {
      method: "POST",
      token: margot.token,
      body: { id: fax.id, html: HTML, photos: [], link: { secret: fax.secret, prints: 1 } },
    });
    expect(r.status).toBe(200);
  });

  it("refuses a link that is not one, or that comes with an address", async () => {
    const margot = await claim("Margot");
    const secret = newSecret();
    for (const extra of [
      { link: {} },
      { link: null },
      { link: { secret: "short", prints: 1 } },
      { link: { secret, prints: 0 } },
      { link: { secret, prints: 33 } },
      { link: { secret, prints: 1 }, to: [number()] },
      {},
    ]) {
      const r = await call("/api/v1/faxes", {
        method: "POST",
        token: margot.token,
        body: { id: crypto.randomUUID(), html: HTML, photos: [], ...extra },
      });
      expect(r.status, JSON.stringify(extra)).toBe(400);
    }
  });

  it("has one page for every fax, which alone may run its script and ask this origin", async () => {
    const get = (path: string) => SELF.fetch(`https://facsimile.fyi${path}`);
    const r = await get(`/f/${crypto.randomUUID()}`);
    expect(r.status).toBe(200);
    const html = await r.text();
    expect(html).toContain('<script src="/message-fax.js"></script>');
    expect(await (await get("/F/anything/")).text()).toBe(html);
    const csp = r.headers.get("content-security-policy") ?? "";
    expect(csp).toContain("script-src 'self'; connect-src 'self'; frame-src 'self'");
    expect(csp).not.toContain("unsafe");
    expect((await env.ASSETS.fetch("https://facsimile.fyi/message-fax.js")).status).toBe(200);
  });
});
