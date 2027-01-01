import { env, SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { readHandle } from "../src/handle";
import { call, claim, poll, send } from "./helpers";

// Links to a person: docs/plans/2026-12-12-deep-links.md.

const HTML = '<article data-form="stamp"><p>Back at you.</p></article>';
const HANDLE = /^[0-9A-HJKMNP-TV-Z]{10}$/;

const get = (path: string, host = "facsimile.fyi") => SELF.fetch(`https://${host}${path}`, { redirect: "manual" });

async function handleOf(s: { handle: string }): Promise<string> {
  expect(s.handle).toMatch(HANDLE);
  return s.handle;
}

// Writes a handle as a person might copy it: lower case, with 1 as l or I and
// 0 as o or O.
function sloppy(h: string): string {
  let n = 0;
  return h.toLowerCase().replace(/[10]/g, (c) => (c === "1" ? (n++ % 2 ? "I" : "l") : n++ % 2 ? "O" : "o"));
}

describe("handles", () => {
  it("reads handles case-insensitively, with I and L as 1 and O as 0", () => {
    expect(readHandle("7k3m9qxa2f")).toBe("7K3M9QXA2F");
    expect(readHandle("IL0O1ilOo0")).toBe("1100111000");
    expect(readHandle("7K3M9QXA2U")).toBeNull();
    expect(readHandle("7K3M9QXA2")).toBeNull();
    expect(readHandle("7K3M9QXA2FF")).toBeNull();
    expect(readHandle("7K3M9-XA2F")).toBeNull();
  });

  it("gives one handle per address on the claim", async () => {
    const a = await claim("Margot");
    const h = await handleOf(a);
    // A second machine on the same number gets the same handle.
    const b = await claim("Margot two", a.number);
    expect(b.handle).toBe(h);
    const other = await claim("Nicholas");
    expect(await handleOf(other)).not.toBe(h);
  });

  it("makes a handle on the poll for a machine claimed before handles", async () => {
    const s = await claim("Old");
    await env.DB.prepare("DELETE FROM handles WHERE number = ?").bind(s.number).run();
    const r = await poll(s);
    expect(r.status).toBe(204);
    const h = r.headers.get("facsimile-handle") ?? "";
    expect(h).toMatch(HANDLE);
    expect(h).not.toBe(s.handle);
    // And keeps it.
    expect((await poll(s)).headers.get("facsimile-handle")).toBe(h);
  });

  it("delivers a fax to ~handle at every machine on the address", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const second = await claim("Nicholas iPad", nicholas.number);
    const h = await handleOf(nicholas);
    const sent = await send(margot, [`~${h}`], HTML);
    expect(sent.status).toBe(201);
    expect(sent.body.recipients).toEqual([{ to: `~${h}`, status: 201 }]);
    const tx = sent.body.transmissions as { to: string }[];
    expect(tx.map((t) => t.to)).toEqual([`~${h}`]);
    for (const s of [nicholas, second]) {
      const r = await poll(s);
      expect(r.status).toBe(200);
      const t = (await r.json()) as { html: string; from: { handle: string }; to: { handle: string } };
      expect(t.html).toBe(HTML);
      expect(t.from.handle).toBe(margot.handle);
      expect(t.to.handle).toBe(h);
    }
    expect(JSON.stringify(sent.body)).not.toContain(nicholas.number);
  });

  it("accepts a handle in lower case and with I, L and O for 1 and 0", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const h = await handleOf(nicholas);
    for (const written of [h.toLowerCase(), sloppy(h)]) {
      const sent = await send(margot, [`~${written}`], HTML);
      expect(sent.status, written).toBe(201);
      expect(sent.body.recipients).toEqual([{ to: `~${h}`, status: 201 }]);
    }
    // Each fax gets one transmission.
    expect((await poll(nicholas)).status).toBe(200);
  });

  it("answers 404 for an unknown handle, as for an unclaimed number", async () => {
    const margot = await claim("Margot");
    const unknown = "ZZZZZZZZZZ";
    const sent = await send(margot, [`~${unknown}`], HTML);
    expect(sent.status).toBe(404);
    expect(sent.body).toEqual({
      error: "unclaimed",
      recipients: [{ to: `~${unknown}`, status: 404, error: "unclaimed" }],
    });

    const nicholas = await claim("Nicholas");
    const mixed = await send(margot, [nicholas.number, `~${unknown}`], HTML);
    expect(mixed.status).toBe(201);
    expect(mixed.body.recipients).toEqual([
      { to: nicholas.number, status: 201 },
      { to: `~${unknown}`, status: 404, error: "unclaimed" },
    ]);
  });

  it("refuses a malformed handle as a bad recipient", async () => {
    const margot = await claim("Margot");
    for (const to of ["~", "~SHORT", "~UUUUUUUUUU", "~7K3M9QXA2F0"]) {
      expect((await send(margot, [to], HTML)).status, to).toBe(400);
    }
  });

  it("gives the sender back the handle in the report, never the address", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const h = await handleOf(nicholas);
    const sent = await send(margot, [`~${h.toLowerCase()}`], HTML);
    const r = await call(`/api/v1/faxes/${sent.id}/report`, { token: margot.token });
    const body = await r.text();
    expect(JSON.parse(body).transmissions[0].to).toBe(`~${h}`);
    expect(body).not.toContain(nicholas.number);
    // Without the ids: a random one can hold the same four digits.
    const uuid = /[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/g;
    expect(body.replace(uuid, "")).not.toContain(nicholas.number.slice(-4));
    // Sent again with the same id: the same answer.
    const again = await send(margot, [`~${h}`], HTML, [], sent.id);
    expect(again.status).toBe(200);
    expect(JSON.stringify(again.body)).not.toContain(nicholas.number);
  });

  it("puts from.handle on the transmission and in the journal", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    await send(margot, [nicholas.number], HTML);
    const t = (await (await poll(nicholas)).json()) as { from: Record<string, unknown> };
    expect(t.from.handle).toBe(margot.handle);
    const j = await call(`/v1/machines/${nicholas.id}/journal`, { token: nicholas.token });
    const journal = (await j.json()) as { transmissions: { from: Record<string, unknown> }[] };
    expect(journal.transmissions[0]?.from.handle).toBe(margot.handle);
  });
});

describe("the page for a link to a person", () => {
  it("shows the name, escaped, with the site's headers and no script", async () => {
    const s = await claim("Margot");
    const r = await get(`/to/${s.handle}/${encodeURIComponent('<b>Mar"got</b>&')}`);
    expect(r.status).toBe(200);
    expect(r.headers.get("content-type")).toContain("text/html");
    const html = await r.text();
    expect(html).toContain("&lt;B&gt;MAR&quot;GOT&lt;/B&gt;&amp;");
    expect(html).not.toContain("<B>");
    expect(html).not.toMatch(/<script/i);
    expect(html).not.toContain(s.number);
    expect(html).not.toContain(s.handle);
    // The same headers as the site's static pages.
    const site = await get("/privacy");
    await site.arrayBuffer();
    for (const h of ["content-security-policy", "referrer-policy", "x-content-type-options", "permissions-policy"]) {
      expect(r.headers.get(h), h).toBe(site.headers.get(h));
    }
  });

  it("is the same page for a known and an unknown handle, in any case", async () => {
    const s = await claim("Margot");
    const known = await (await get(`/to/${s.handle}/MARGOT`)).text();
    expect(known).toContain("<h1>MARGOT</h1>");
    for (const path of ["/to/ZZZZZZZZZZ/MARGOT", "/TO/ZZZZZZZZZZ/margot", `/To/${sloppy(s.handle)}/Margot/`]) {
      const r = await get(path);
      expect(r.status, path).toBe(200);
      expect(await r.text(), path).toBe(known);
    }
  });

  it("leaves out a name over 32 characters, and a missing one", async () => {
    const long = await (await get(`/to/ZZZZZZZZZZ/${"A".repeat(33)}`)).text();
    expect(long).not.toContain("A".repeat(33));
    const none = await (await get("/to/ZZZZZZZZZZ")).text();
    expect(long).toBe(none);
    expect(none).toContain("<h1>Someone</h1>");
    const exact = await (await get(`/to/ZZZZZZZZZZ/${"é".repeat(32)}`)).text();
    expect(exact).toContain(`<h1>${"É".repeat(32)}</h1>`);
  });

  it("is not served on the print host", async () => {
    const r = await get("/to/ZZZZZZZZZZ/MARGOT", "print.facsimile.fyi");
    expect(r.status).toBe(404);
    expect(await r.json()).toEqual({ error: "not-found" });
  });
});

describe("the page for an e-reader's pairing code", () => {
  it("shows a well-formed code as XXXX-XXXX, in any case, with the site's headers", async () => {
    const page = await (await get("/r/ABCD-EFGH")).text();
    expect(page).toContain("<h1>ABCD-EFGH</h1>");
    expect(page).toContain('<a class="eyebrow" href="https://artifact.com/" aria-label="Artifact"><svg ');
    expect(page).not.toMatch(/<script/i);
    for (const path of ["/r/abcdefgh", "/R/abcd-efgh/", "/r/ABCD%20EFGH"]) {
      const r = await get(path);
      expect(r.status, path).toBe(200);
      expect(await r.text(), path).toBe(page);
    }
    const r = await get("/r/ABCD-EFGH");
    await r.arrayBuffer();
    expect(r.headers.get("content-security-policy")).toContain("default-src 'none'");
  });

  it("leaves out a code that is not one", async () => {
    for (const path of ["/r/%3Cb%3E", "/r/OOOO-0000", "/r/", "/r/%E0%A4%A"]) {
      const html = await (await get(path)).text();
      expect(html, path).toContain("<h1>Pair an e-reader</h1>");
      expect(html, path).not.toContain("<b>");
    }
  });

  it("is not served on the print host", async () => {
    expect((await get("/r/ABCD-EFGH", "print.facsimile.fyi")).status).toBe(404);
  });
});

describe("the CrossPoint plugin", () => {
  it("has a page that links its files", async () => {
    for (const path of ["/crosspoint", "/crosspoint/"]) {
      const r = await get(path);
      expect(r.status, path).toBe(200);
      const html = await r.text();
      expect(html).toContain('href="/crosspoint/device.json"');
      expect(html).toContain('href="/crosspoint/README.md"');
    }
  });

  it("serves the plugin's files, with the server written in", async () => {
    const r = await env.ASSETS.fetch("https://facsimile.fyi/crosspoint/device.json");
    expect(r.status).toBe(200);
    const device = (await r.json()) as Record<string, Record<string, unknown>>;
    expect(device.token).toEqual({ file: "token.json", path: "token" });
    expect(device.auth?.type).toBe("device_code");
    expect(device.browse?.url).toBe("https://facsimile.fyi/v1/reader/catalog");
    expect(device.config).toBeUndefined();
    const readme = await env.ASSETS.fetch("https://facsimile.fyi/crosspoint/README.md");
    expect(readme.status).toBe(200);
    expect(await readme.text()).toContain("FACSIMILE");
  });
});

describe("the Raspberry Pi installer", () => {
  it("serves install.sh and the two files it fetches", async () => {
    const install = await env.ASSETS.fetch("https://facsimile.fyi/pi/install.sh");
    expect(install.status).toBe(200);
    expect(await install.text()).toContain("https://facsimile.fyi/pi");
    for (const name of ["facsimile_pi.py", "facsimile-pi.service"]) {
      const r = await env.ASSETS.fetch(`https://facsimile.fyi/pi/${name}`);
      expect(r.status, name).toBe(200);
      expect((await r.text()).length, name).toBeGreaterThan(0);
    }
  });
});

describe(".well-known", () => {
  it("serves the apple-app-site-association as JSON", async () => {
    const r = await get("/.well-known/apple-app-site-association");
    expect(r.status).toBe(200);
    expect(r.headers.get("content-type")).toBe("application/json");
    expect(await r.json()).toEqual({
      applinks: {
        details: [
          {
            appIDs: ["TVA9Z8LD95.com.artifact.facsimile"],
            components: [
              { "/": "/to/*", caseSensitive: false },
              { "/": "/r/*", caseSensitive: false },
            ],
          },
        ],
      },
      webcredentials: { apps: ["TVA9Z8LD95.com.artifact.facsimile"] },
    });
  });

  it("serves assetlinks.json as JSON", async () => {
    const r = await get("/.well-known/assetlinks.json");
    expect(r.status).toBe(200);
    expect(r.headers.get("content-type")).toBe("application/json");
    const body = (await r.json()) as {
      relation: string[];
      target: { namespace: string; package_name: string; sha256_cert_fingerprints: string[] };
    }[];
    expect(body).toHaveLength(1);
    expect(body[0]?.relation).toEqual([
      "delegate_permission/common.handle_all_urls",
      "delegate_permission/common.get_login_creds",
    ]);
    expect(body[0]?.target.namespace).toBe("android_app");
    expect(body[0]?.target.package_name).toBe("com.artifact.facsimile");
    expect(body[0]?.target.sha256_cert_fingerprints).toHaveLength(4);
    for (const f of body[0]?.target.sha256_cert_fingerprints ?? [])
      expect(f).toMatch(/^([0-9A-F]{2}:){31}[0-9A-F]{2}$/);
  });

  it("serves neither on the print host", async () => {
    for (const path of ["/.well-known/apple-app-site-association", "/.well-known/assetlinks.json"]) {
      expect((await get(path, "print.facsimile.fyi")).status, path).toBe(404);
    }
  });
});
