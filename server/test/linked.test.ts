import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { mask } from "../src/index";
import { address, call, claim, DEV_CODE, type Machine, number, poll, send } from "./helpers";

// vitest.config.ts's REVIEW_ADDRESS.
const REVIEW = "review@example.com";
const HTML = "<article><p>Hi</p></article>";

interface Account {
  sendFrom: string;
  numbers: { number: string; handle: string; default: boolean }[];
}

const email = () => `m${crypto.randomUUID().slice(0, 8)}@example.com`;

const link = (s: Pick<Machine, "token">, num: string, code: unknown = DEV_CODE) =>
  call("/api/v1/account/numbers", { method: "POST", token: s.token, body: { number: num, code } });

const unlink = (s: Pick<Machine, "token">, num: string) =>
  call(`/api/v1/account/numbers/${encodeURIComponent(num)}`, { method: "DELETE", token: s.token });

const makeDefault = (s: Pick<Machine, "token">, num: string) =>
  call("/api/v1/account/default", { method: "PUT", token: s.token, body: { number: num } });

async function account(s: Pick<Machine, "token">): Promise<Account> {
  const r = await call("/api/v1/account", { token: s.token });
  expect(r.status).toBe(200);
  return (await r.json()) as Account;
}

async function linked(s: Pick<Machine, "token">, num: string): Promise<Account> {
  const r = await link(s, num);
  expect(r.status, await r.clone().text()).toBe(200);
  return (await r.json()) as Account;
}

// Polls everything out, printing each, and returns what came.
async function printAll(s: Machine) {
  const got: { id: string; ref: string; from: Record<string, unknown>; to: Record<string, unknown> }[] = [];
  for (;;) {
    const r = await poll(s);
    if (r.status === 204) return got;
    const t = (await r.json()) as (typeof got)[number];
    got.push(t);
    expect((await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: s.token })).status).toBe(204);
  }
}

describe("linking an address", () => {
  it("links an address proven by its code and answers the account in join order", async () => {
    const margot = await claim("Margot");
    const addr = email();
    const a = await linked(margot, addr);
    expect(a.sendFrom).toBe(margot.number);
    expect(a.numbers.map((n) => [n.number, n.default])).toEqual([
      [margot.number, true],
      [addr, false],
    ]);
    expect(a.numbers[0]?.handle).toBe(margot.handle);
    expect(a.numbers[1]?.handle).toMatch(/^[0-9A-Z]{10}$/);
    expect(await account(margot)).toEqual(a);
    // Again: already linked, 200 with the same account.
    expect(await linked(margot, addr)).toEqual(a);
  });

  it("refuses a wrong code with 403 code-rejected and links nothing", async () => {
    const margot = await claim("Margot");
    const addr = email();
    const r = await link(margot, addr, "123456");
    expect(r.status).toBe(403);
    expect(await r.json()).toEqual({ error: "code-rejected" });
    expect((await account(margot)).numbers).toHaveLength(1);
    expect(await env.DB.prepare("SELECT 1 FROM numbers WHERE number = ?").bind(addr).first()).toBeNull();
    const bad = await link(margot, addr, "12a");
    expect(bad.status).toBe(400);
    expect(await bad.json()).toEqual({ error: "bad-code" });
  });

  it("refuses an unverified machine with 403 unverified", async () => {
    const old = await claim("Old");
    await env.DB.prepare("UPDATE machines SET verified = NULL WHERE id = ?").bind(old.id).run();
    const r = await link(old, email());
    expect(r.status).toBe(403);
    expect(await r.json()).toEqual({ error: "unverified" });
    expect((await link({ token: "fx_nope" }, email())).status).toBe(401);
  });

  it("refuses the review account either way with 403 review-only", async () => {
    const margot = await claim("Margot");
    const r = await link(margot, REVIEW);
    expect(r.status).toBe(403);
    expect(await r.json()).toEqual({ error: "review-only" });
    const claimed = await call("/api/v1/machines", {
      method: "POST",
      body: { name: "Reviewer", number: REVIEW, kind: "phone", width: 384 },
      headers: { "cf-connecting-ip": address() },
    });
    const reviewer = (await claimed.json()) as Machine;
    const r2 = await link(reviewer, email());
    expect(r2.status).toBe(403);
    expect(await r2.json()).toEqual({ error: "review-only" });
  });

  it("answers sendFrom and numbers on a claim", async () => {
    const num = number();
    const r = await call("/api/v1/machines", {
      method: "POST",
      body: { name: "Margot", number: num, kind: "phone", width: 384, code: DEV_CODE },
    });
    const b = (await r.json()) as Account & { handle: string };
    expect(b.sendFrom).toBe(num);
    expect(b.numbers).toEqual([{ number: num, handle: b.handle, default: true }]);
  });
});

describe("receiving on linked addresses", () => {
  it("delivers a fax to a linked address to the machine claimed on the other", async () => {
    const margot = await claim("Margot");
    const addr = email();
    await linked(margot, addr);
    const nicholas = await claim("Nicholas");
    const sent = await send(nicholas, [addr], HTML);
    expect(sent.status).toBe(201);
    expect(sent.body.recipients).toEqual([{ to: addr, status: 201 }]);
    const [t] = await printAll(margot);
    expect(t?.to.number).toBe(mask(addr));
  });

  it("sends one transmission per machine when two linked addresses are both in `to`", async () => {
    const margot = await claim("Margot");
    const second = await claim("Margot printer", margot.number);
    const addr = email();
    await linked(margot, addr);
    const nicholas = await claim("Nicholas");
    const sent = await send(nicholas, [margot.number, addr], HTML);
    expect(sent.status).toBe(201);
    expect(sent.body.recipients).toEqual([
      { to: margot.number, status: 201 },
      { to: addr, status: 201 },
    ]);
    expect(sent.body.transmissions).toHaveLength(1);
    expect(await printAll(margot)).toHaveLength(1);
    expect(await printAll(second)).toHaveLength(1);
  });

  it("takes only the address added, and leaves its account the rest", async () => {
    const margot = await claim("Margot");
    const other = await claim("Other");
    const kept = email();
    await linked(other, kept);
    const nicholas = await claim("Nicholas");
    const a = await linked(margot, other.number);
    expect(a.sendFrom).toBe(margot.number);
    expect(a.numbers.map((n) => n.number)).toEqual([margot.number, other.number]);
    // The phone claimed on it stays on its own account, on the address left.
    const b = await account(other);
    expect(b.sendFrom).toBe(kept);
    expect(b.numbers.map((n) => [n.number, n.default])).toEqual([[kept, true]]);

    await send(nicholas, [other.number], HTML);
    expect(await printAll(margot)).toHaveLength(1);
    expect(await printAll(other)).toHaveLength(0);
    await send(nicholas, [kept], HTML);
    expect(await printAll(margot)).toHaveLength(0);
    expect(await printAll(other)).toHaveLength(1);
  });

  it("keeps the other account's default when another address is taken", async () => {
    const margot = await claim("Margot");
    const other = await claim("Other");
    const taken = email();
    await linked(other, taken);
    await linked(margot, taken);
    expect((await account(other)).sendFrom).toBe(other.number);
  });

  it("signs out every phone of an account whose only address is taken", async () => {
    const margot = await claim("Margot");
    const other = await claim("Other");
    const second = await claim("Other tablet", other.number);
    await env.DB.batch([
      env.DB.prepare(
        "INSERT INTO push_tokens (machine, platform, token, updated) VALUES (?1, 'ios', 'push-' || ?1, 0)",
      ).bind(other.id),
      env.DB.prepare("INSERT INTO readers (machine, token_hash, created) VALUES (?1, 'reader-' || ?1, 0)").bind(
        other.id,
      ),
    ]);
    const nicholas = await claim("Nicholas");
    const waiting = await send(nicholas, [other.number], HTML);
    await linked(margot, other.number);

    for (const m of [other, second]) {
      const r = await call("/api/v1/account", { token: m.token });
      expect(r.status).toBe(401);
      expect(await r.json()).toEqual({ error: "unauthorized" });
      expect((await poll(m)).status).toBe(401);
    }
    for (const table of ["push_tokens", "readers"]) {
      expect(await env.DB.prepare(`SELECT 1 FROM ${table} WHERE machine = ?`).bind(other.id).first()).toBeNull();
    }
    // What was held for the address, and what comes next, is the new owner's alone.
    expect((await printAll(margot)).map((t) => t.ref)).toEqual([waiting.body.ref]);
    const sent = await send(nicholas, [other.number], HTML);
    expect(sent.body.transmissions).toHaveLength(1);

    // The phone can be set up again, on another address.
    expect((await account(await claim("Other", email()))).numbers).toHaveLength(1);
  });

  it("still lets a second phone join by claiming the same address", async () => {
    const margot = await claim("Margot");
    const second = await claim("Margot tablet", margot.number);
    const nicholas = await claim("Nicholas");
    await send(nicholas, [margot.number], HTML);
    expect(await printAll(margot)).toHaveLength(1);
    expect(await printAll(second)).toHaveLength(1);
  });

  it("delivers a fax held for an unclaimed address when it is linked", async () => {
    const nicholas = await claim("Nicholas");
    const addr = email();
    const held = await send(nicholas, [addr], HTML);
    expect(held.body.recipients).toEqual([{ to: addr, status: 202 }]);
    const margot = await claim("Margot");
    await linked(margot, addr);
    const got = await printAll(margot);
    expect(got.map((t) => t.ref)).toEqual([held.body.ref]);
    expect(got[0]?.to.number).toBe(mask(addr));
    expect(await env.DB.prepare("SELECT 1 FROM pending WHERE number = ?").bind(addr).first()).toBeNull();
  });

  it("claims a machine on a linked address with the token of one on the account", async () => {
    const margot = await claim("Margot");
    const addr = email();
    await linked(margot, addr);
    const bridge = await claim("Margot printer", addr, margot.token);
    expect(bridge.number).toBe(addr);
    expect((await account(bridge)).sendFrom).toBe(margot.number);
    // Not for an address of another account.
    const nicholas = await claim("Nicholas");
    const r = await call("/api/v1/machines", {
      method: "POST",
      token: margot.token,
      body: { name: "X", number: nicholas.number, kind: "bridge", width: 384 },
    });
    expect(r.status).toBe(403);
  });
});

describe("the default address", () => {
  it("heads every fax with the default and its handle", async () => {
    const margot = await claim("Margot");
    const addr = email();
    const a = await linked(margot, addr);
    const changed = await makeDefault(margot, addr);
    expect(changed.status).toBe(200);
    const b = (await changed.json()) as Account;
    expect(b.sendFrom).toBe(addr);
    expect(b.numbers.map((n) => n.default)).toEqual([false, true]);
    const nicholas = await claim("Nicholas");
    await send(margot, [nicholas.number], HTML);
    const j = await call(`/v1/machines/${nicholas.id}/journal`, { token: nicholas.token });
    const journal = (await j.json()) as { transmissions: { from: Record<string, unknown> }[] };
    expect(journal.transmissions[0]?.from).toMatchObject({ number: mask(addr), handle: a.numbers[1]?.handle });
    const [t] = await printAll(nicholas);
    expect(t?.from).toEqual({ name: "MARGOT", number: mask(addr), handle: a.numbers[1]?.handle });
  });

  it("refuses an address not on the account with 404 not-found", async () => {
    const margot = await claim("Margot");
    const nicholas = await claim("Nicholas");
    const r = await makeDefault(margot, nicholas.number);
    expect(r.status).toBe(404);
    expect(await r.json()).toEqual({ error: "not-found" });
  });
});

describe("removing an address", () => {
  it("refuses the last address with 409 and an unknown one with 404", async () => {
    const margot = await claim("Margot");
    const last = await unlink(margot, margot.number);
    expect(last.status).toBe(409);
    expect(await last.json()).toEqual({ error: "last-number" });
    const missing = await unlink(margot, email());
    expect(missing.status).toBe(404);
    expect(await missing.json()).toEqual({ error: "not-found" });
  });

  it("moves the default to the oldest left, and holds faxes to the removed address", async () => {
    const margot = await claim("Margot");
    const a1 = email();
    const a2 = email();
    await linked(margot, a1);
    await linked(margot, a2);
    const r = await unlink(margot, margot.number);
    expect(r.status).toBe(200);
    const after = (await r.json()) as Account;
    expect(after.sendFrom).toBe(a1);
    expect(after.numbers.map((n) => [n.number, n.default])).toEqual([
      [a1, true],
      [a2, false],
    ]);
    // The machine claimed on the removed address stays on the account.
    expect(await account(margot)).toEqual(after);
    const nicholas = await claim("Nicholas");
    const held = await send(nicholas, [margot.number], HTML);
    expect(held.status).toBe(201);
    expect(held.body.recipients).toEqual([{ to: margot.number, status: 202 }]);
    expect(await printAll(margot)).toHaveLength(0);
    // Its own account sends from itself.
    const row = await env.DB.prepare(
      "SELECT a.send_from FROM numbers n JOIN accounts a ON a.id = n.account WHERE n.number = ?",
    )
      .bind(margot.number)
      .first<{ send_from: string }>();
    expect(row?.send_from).toBe(margot.number);
  });
});
