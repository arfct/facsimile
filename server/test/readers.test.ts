import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import * as worker from "../src/index";
import { call, claim } from "./helpers";

// A 1-bit 8x1 BMP: enough header for the "BM" and size checks.
function bmp(extra = 0): Uint8Array {
  const b = new Uint8Array(70 + extra);
  b[0] = 0x42;
  b[1] = 0x4d;
  return b;
}

const put = (id: string, token: string, body: Uint8Array, type = "image/bmp") =>
  call(`/v1/machines/${id}/reader/screen`, { method: "PUT", token, body, headers: { "content-type": type } });

interface Pairing {
  device_code: string;
  user_code: string;
  verification_uri: string;
  interval: number;
  expires_in: number;
}

async function startPairing(): Promise<Pairing> {
  const r = await call("/v1/reader/pair", { method: "POST" });
  expect(r.status).toBe(200);
  return (await r.json()) as Pairing;
}

const pollPairing = (deviceCode: unknown) =>
  call("/v1/reader/pair/poll", { method: "POST", body: { device_code: deviceCode } });

const approve = (id: string, token: string, code: unknown) =>
  call(`/v1/machines/${id}/reader/pair`, { method: "POST", token, body: { code } });

// Pairs a reader with the machine the way the plugin and the app do: start,
// approve, poll. Answers the reader's token.
async function addReader(id: string, token: string): Promise<string> {
  const p = await startPairing();
  expect((await approve(id, token, p.user_code)).status).toBe(204);
  const r = await pollPairing(p.device_code);
  expect(r.status).toBe(200);
  const b = (await r.json()) as { access_token: string };
  expect(b.access_token).toMatch(/^rd_[A-Za-z0-9_-]{43}$/);
  return b.access_token;
}

describe("pairing an e-reader", () => {
  it("starts a pairing with a device code, a user code and its link", async () => {
    const p = await startPairing();
    expect(p.device_code).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(p.user_code).toMatch(/^[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$/);
    expect(p.verification_uri).toBe(`https://facsimile.fyi/r/${p.user_code}`);
    expect(p.interval).toBe(5);
    expect(p.expires_in).toBe(600);
  });

  it("keeps the reader waiting until the phone approves", async () => {
    const p = await startPairing();
    const r = await pollPairing(p.device_code);
    expect(r.status).toBe(400);
    expect(await r.json()).toEqual({ error: "authorization_pending" });
  });

  it("gives the token once, after approval", async () => {
    const m = await claim("Margot");
    const p = await startPairing();
    expect((await approve(m.id, m.token, p.user_code)).status).toBe(204);
    const first = await pollPairing(p.device_code);
    expect(first.status).toBe(200);
    const { access_token } = (await first.json()) as { access_token: string };
    expect(access_token).toMatch(/^rd_/);
    const again = await pollPairing(p.device_code);
    expect(again.status).toBe(400);
    expect(await again.json()).toEqual({ error: "expired_token" });
    // The pairing is gone, so the code cannot be approved again.
    const late = await approve(m.id, m.token, p.user_code);
    expect(late.status).toBe(404);
    expect(await late.json()).toEqual({ error: "unknown-code" });
  });

  it("answers expired_token for an unknown or malformed device code", async () => {
    for (const code of ["nope", "", 7, null]) {
      const r = await pollPairing(code);
      expect(r.status).toBe(400);
      expect(await r.json()).toEqual({ error: "expired_token" });
    }
  });

  it("refuses an expired pairing, to the phone and to the reader", async () => {
    const m = await claim("Margot");
    const p = await startPairing();
    const code = p.user_code.replace("-", "");
    await env.DB.prepare("UPDATE reader_pairings SET expires = ? WHERE user_code = ?")
      .bind(Date.now() - 1, code)
      .run();
    const r = await approve(m.id, m.token, p.user_code);
    expect(r.status).toBe(410);
    expect(await r.json()).toEqual({ error: "expired-code" });
    const polled = await pollPairing(p.device_code);
    expect(await polled.json()).toEqual({ error: "expired_token" });
    // Polling an expired pairing deletes it.
    expect(await env.DB.prepare("SELECT 1 FROM reader_pairings WHERE user_code = ?").bind(code).first()).toBeNull();
  });

  it("deletes expired pairings when one starts", async () => {
    const p = await startPairing();
    const code = p.user_code.replace("-", "");
    await env.DB.prepare("UPDATE reader_pairings SET expires = ? WHERE user_code = ?")
      .bind(Date.now() - 1, code)
      .run();
    await startPairing();
    expect(await env.DB.prepare("SELECT 1 FROM reader_pairings WHERE user_code = ?").bind(code).first()).toBeNull();
  });

  it("answers 404 unknown-code for a code that was never given", async () => {
    const m = await claim("Margot");
    for (const code of ["ZZZZ-ZZZZ", "ABCD", "OOOO-0000", ""]) {
      const r = await approve(m.id, m.token, code);
      expect(r.status, code).toBe(404);
      expect(await r.json()).toEqual({ error: "unknown-code" });
    }
    expect((await approve(m.id, m.token, 12345678)).status).toBe(400);
  });

  it("takes the code in any case, with or without spaces and hyphens", async () => {
    const m = await claim("Margot");
    for (const form of [
      (c: string) => c.toLowerCase(),
      (c: string) => c.replace("-", ""),
      (c: string) => ` ${c.replace("-", " - ")} `,
    ]) {
      const p = await startPairing();
      expect((await approve(m.id, m.token, form(p.user_code))).status).toBe(204);
      expect((await pollPairing(p.device_code)).status).toBe(200);
    }
  });

  it("does not let another machine take a code already approved", async () => {
    const m = await claim("Margot");
    const other = await claim("Rosa");
    const p = await startPairing();
    expect((await approve(m.id, m.token, p.user_code)).status).toBe(204);
    expect((await approve(other.id, other.token, p.user_code)).status).toBe(404);
    // Approving one's own code again changes nothing.
    expect((await approve(m.id, m.token, p.user_code)).status).toBe(204);
    const rd = (await (await pollPairing(p.device_code)).json()) as { access_token: string };
    await put(m.id, m.token, bmp());
    expect((await call("/v1/reader/screen.bmp", { token: rd.access_token })).status).toBe(200);
  });

  it("needs the machine's own token to approve", async () => {
    const m = await claim("Margot");
    const other = await claim("Rosa");
    const p = await startPairing();
    expect((await approve(m.id, other.token, p.user_code)).status).toBe(403);
    expect((await approve(m.id, "fx_nope", p.user_code)).status).toBe(401);
    expect((await pollPairing(p.device_code)).status).toBe(400);
  });

  it("replaces the earlier reader at approval and keeps the page", async () => {
    const m = await claim("Margot");
    const first = await addReader(m.id, m.token);
    expect((await put(m.id, m.token, bmp(1))).status).toBe(204);
    const p = await startPairing();
    expect((await approve(m.id, m.token, p.user_code)).status).toBe(204);
    // The earlier reader stops at once; the phone can upload before the new
    // reader has polled.
    expect((await call("/v1/reader/screen.bmp", { token: first })).status).toBe(401);
    expect((await put(m.id, m.token, bmp(2))).status).toBe(204);
    const r = await pollPairing(p.device_code);
    const { access_token } = (await r.json()) as { access_token: string };
    const s = await call("/v1/reader/screen.bmp", { token: access_token });
    expect(s.status).toBe(200);
    expect((await s.arrayBuffer()).byteLength).toBe(72);
  });

  it("gives no token when the reader was removed after approval", async () => {
    const m = await claim("Margot");
    const p = await startPairing();
    await approve(m.id, m.token, p.user_code);
    expect((await call(`/v1/machines/${m.id}/reader`, { method: "DELETE", token: m.token })).status).toBe(204);
    expect(await (await pollPairing(p.device_code)).json()).toEqual({ error: "expired_token" });
  });

  it("gives no token to a pairing another approval replaced", async () => {
    const m = await claim("Margot");
    const a = await startPairing();
    const b = await startPairing();
    await approve(m.id, m.token, a.user_code);
    await approve(m.id, m.token, b.user_code);
    expect(await (await pollPairing(a.device_code)).json()).toEqual({ error: "expired_token" });
    expect((await pollPairing(b.device_code)).status).toBe(200);
  });

  it("no longer makes a reader token directly", async () => {
    const m = await claim("Margot");
    expect((await call(`/v1/machines/${m.id}/reader`, { method: "POST", token: m.token })).status).toBe(405);
  });
});

describe("the reader's catalog", () => {
  it("is empty before the first page", async () => {
    const m = await claim("Margot");
    const rd = await addReader(m.id, m.token);
    const r = await call("/v1/reader/catalog", { token: rd });
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ items: [] });
  });

  it("lists the newest page as one row with the machine's name", async () => {
    const m = await claim("Margot");
    const rd = await addReader(m.id, m.token);
    await put(m.id, m.token, bmp());
    const r = await call("/v1/reader/catalog", { token: rd });
    expect(await r.json()).toEqual({ items: [{ id: "newest", title: "NEWEST FAX", author: "Margot" }] });
  });

  it("answers 401 to any other token", async () => {
    const m = await claim("Margot");
    for (const token of [undefined, m.token, "rd_nope"]) {
      const r = await call("/v1/reader/catalog", { token });
      expect(r.status).toBe(401);
    }
  });
});

describe("e-readers", () => {
  it("serves the newest uploaded page to the reader's token", async () => {
    const m = await claim("Margot");
    const rd = await addReader(m.id, m.token);
    expect((await put(m.id, m.token, bmp(1))).status).toBe(204);
    expect((await put(m.id, m.token, bmp(2))).status).toBe(204);
    const r = await call("/v1/reader/screen.bmp", { token: rd });
    expect(r.status).toBe(200);
    expect(r.headers.get("content-type")).toBe("image/bmp");
    expect(r.headers.get("cache-control")).toBe("no-store");
    expect((await r.arrayBuffer()).byteLength).toBe(72);
  });

  it("answers 404 no-screen before the first page", async () => {
    const m = await claim("Margot");
    const rd = await addReader(m.id, m.token);
    const r = await call("/v1/reader/screen.bmp", { token: rd });
    expect(r.status).toBe(404);
    expect(await r.json()).toEqual({ error: "no-screen" });
  });

  it("refuses a page when no reader is set up, and stores nothing", async () => {
    const m = await claim("Margot");
    const r = await put(m.id, m.token, bmp());
    expect(r.status).toBe(404);
    expect(await r.json()).toEqual({ error: "no-reader" });
    expect(await env.CONTENT.head(`screens/${m.id}.bmp`)).toBeNull();
  });

  it("refuses anything that is not a BMP up to 1 MB", async () => {
    const m = await claim("Margot");
    await addReader(m.id, m.token);
    expect((await put(m.id, m.token, bmp(), "image/png")).status).toBe(415);
    expect((await put(m.id, m.token, new Uint8Array(70))).status).toBe(400);
    expect((await put(m.id, m.token, bmp(1024 * 1024))).status).toBe(413);
  });

  it("works only with the reader paired last", async () => {
    const m = await claim("Margot");
    const first = await addReader(m.id, m.token);
    const second = await addReader(m.id, m.token);
    await put(m.id, m.token, bmp());
    expect((await call("/v1/reader/screen.bmp", { token: first })).status).toBe(401);
    expect((await call("/v1/reader/screen.bmp", { token: second })).status).toBe(200);
  });

  it("forgets the reader and its page on DELETE", async () => {
    const m = await claim("Margot");
    const rd = await addReader(m.id, m.token);
    await put(m.id, m.token, bmp());
    expect((await call(`/v1/machines/${m.id}/reader`, { method: "DELETE", token: m.token })).status).toBe(204);
    expect((await call("/v1/reader/screen.bmp", { token: rd })).status).toBe(401);
    expect((await call("/v1/reader/catalog", { token: rd })).status).toBe(401);
    expect(await env.CONTENT.head(`screens/${m.id}.bmp`)).toBeNull();
  });

  it("keeps machine and reader tokens apart", async () => {
    const m = await claim("Margot");
    const other = await claim("Rosa");
    const rd = await addReader(m.id, m.token);
    // A machine token does not read a screen; a reader token is not a machine.
    expect((await call("/v1/reader/screen.bmp", { token: m.token })).status).toBe(401);
    expect((await call(`/v1/machines/${m.id}/poll`, { token: rd })).status).toBe(401);
    expect((await put(m.id, rd, bmp())).status).toBe(401);
    // Another machine cannot feed this machine's reader.
    expect((await put(m.id, other.token, bmp())).status).toBe(403);
  });
});

// workerd refuses to start when the entry module exports a value that is not
// a function or a handler (wrangler dev failed on an exported string), and
// the test pool does not notice.
it("exports only functions and handlers from the Worker's entry", () => {
  for (const [name, value] of Object.entries(worker)) {
    expect(typeof value === "function" || (name === "default" && typeof value === "object"), name).toBe(true);
  }
});
