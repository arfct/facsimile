import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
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

async function addReader(id: string, token: string): Promise<string> {
  const r = await call(`/v1/machines/${id}/reader`, { method: "POST", token });
  expect(r.status).toBe(201);
  const b = (await r.json()) as { token: string };
  expect(b.token).toMatch(/^rd_[A-Za-z0-9_-]{43}$/);
  return b.token;
}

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

  it("works only with the reader set up last", async () => {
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
    // Another machine cannot set up or feed this machine's reader.
    expect((await call(`/v1/machines/${m.id}/reader`, { method: "POST", token: other.token })).status).toBe(403);
    expect((await put(m.id, other.token, bmp())).status).toBe(403);
  });
});
