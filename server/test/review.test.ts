import { createExecutionContext, env } from "cloudflare:test";
import { afterEach, describe, expect, it, vi } from "vitest";
import worker from "../src/index";
import { REVIEW_CLAIMS_PER_ADDRESS } from "../src/review";
import { SAMPLE_FAXES } from "../src/sample-fax";
import { address, call, claim, type Machine, number, poll, requestCode, send, TWILIO } from "./helpers";

// vitest.config.ts's REVIEW_ADDRESS.
const REVIEW = "review@example.com";
const HTML = "<article><p>Hi</p></article>";

afterEach(() => {
  vi.restoreAllMocks();
});

async function claimReview(body: Record<string, unknown> = {}, ip = address()): Promise<Response> {
  return call("/api/v1/machines", {
    method: "POST",
    body: { name: "Reviewer", number: REVIEW, kind: "phone", width: 384, ...body },
    headers: { "cf-connecting-ip": ip },
  });
}

async function reviewMachine(): Promise<Machine> {
  const r = await claimReview();
  expect(r.status).toBe(201);
  return (await r.json()) as Machine;
}

// Calls the Worker directly with some bindings changed.
async function direct(overrides: Record<string, unknown>, path: string, body: unknown): Promise<Response> {
  const req = new Request(`https://facsimile.test${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", "cf-connecting-ip": address() },
    body: JSON.stringify(body),
  });
  return worker.fetch(
    req as Parameters<typeof worker.fetch>[0],
    { ...env, ...overrides } as typeof env,
    createExecutionContext(),
  );
}

async function printAll(s: Machine) {
  const got: Record<string, unknown>[] = [];
  for (;;) {
    const r = await poll(s);
    if (r.status === 204) return got;
    const t = (await r.json()) as Record<string, unknown>;
    got.push(t);
    expect((await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: s.token })).status).toBe(204);
  }
}

describe("signing in as the review account", () => {
  it("needs no code: asking for one answers 200 codeRequired false", async () => {
    const r = await requestCode(REVIEW);
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ codeRequired: false });
    // Nothing is counted against it.
    for (let i = 0; i < 5; i++) expect((await requestCode(REVIEW)).status).toBe(200);
  });

  it("claims with no code, with any code, and in any case", async () => {
    const plain = await claimReview();
    expect(plain.status).toBe(201);
    expect(((await plain.json()) as Machine).number).toBe(REVIEW);
    expect((await claimReview({ code: "123456" })).status).toBe(201);
    expect((await claimReview({ number: "Review@Example.COM" })).status).toBe(201);
  });

  it("sends no text or mail and calls no provider, with Twilio and the EMAIL binding set", async () => {
    const fetchSpy = vi.spyOn(globalThis, "fetch").mockImplementation(async () => Response.json({}));
    const mail = vi.fn(async () => ({ messageId: "x" }));
    const live = { ...TWILIO, VERIFY_DEV_CODE: "", EMAIL: { send: mail } };
    const r = await direct(live, "/api/v1/verifications", { number: REVIEW });
    expect(r.status).toBe(200);
    const c = await direct(live, "/api/v1/machines", { name: "R", number: REVIEW, kind: "phone", width: 384 });
    expect(c.status).toBe(201);
    expect(fetchSpy).not.toHaveBeenCalled();
    expect(mail).not.toHaveBeenCalled();
    // Another address still gets its code by mail, and a number by Twilio.
    expect((await direct(live, "/api/v1/verifications", { number: "someone@example.com" })).status).toBe(202);
    expect(mail).toHaveBeenCalledTimes(1);
    expect((await direct(live, "/api/v1/verifications", { number: number() })).status).toBe(202);
    expect(fetchSpy).toHaveBeenCalledTimes(1);
  });

  it("leaves every other address needing a code", async () => {
    const other = "someone.else@example.com";
    const none = await call("/api/v1/machines", {
      method: "POST",
      body: { name: "M", number: other, kind: "phone", width: 384 },
    });
    expect(none.status).toBe(401);
    const wrong = await call("/api/v1/machines", {
      method: "POST",
      body: { name: "M", number: number(), kind: "phone", width: 384, code: "999999" },
    });
    expect(wrong.status).toBe(403);
    expect((await requestCode(number())).status).toBe(202);
  });

  it(`allows ${REVIEW_CLAIMS_PER_ADDRESS} claims an hour from one client address, then 429`, async () => {
    const ip = address();
    for (let i = 0; i < REVIEW_CLAIMS_PER_ADDRESS; i++) expect((await claimReview({}, ip)).status).toBe(201);
    const r = await claimReview({}, ip);
    expect(r.status).toBe(429);
    expect(await r.json()).toEqual({ error: "too-many-requests" });
    expect((await claimReview({}, address())).status).toBe(201);
  });
});

describe("the review account's roll", () => {
  it("gets the sample faxes, in order, on every sign-in", async () => {
    for (let round = 0; round < 2; round++) {
      const s = await reviewMachine();
      const got = await printAll(s);
      expect(got.map((t) => t.html)).toEqual(SAMPLE_FAXES.map((f) => f.html));
      expect(got.map((t) => t.photos)).toEqual(SAMPLE_FAXES.map((f) => f.photos.length));
      for (const t of got) expect(t.from).toEqual({ name: "FACSIMILE", number: "FACSIMILE.FYI", handle: null });
    }
  });

  it("serves the sample's picture, and deletes each sample once printed", async () => {
    const s = await reviewMachine();
    const r = await poll(s);
    const t = (await r.json()) as { id: string };
    const img = await call(`/v1/transmissions/${t.id}/photos/0`, { token: s.token });
    expect(img.status).toBe(200);
    expect(img.headers.get("content-type")).toBe("image/png");
    const png = new Uint8Array(await img.arrayBuffer());
    expect([...png.slice(1, 4)].map((c) => String.fromCharCode(c)).join("")).toBe("PNG");
    expect((await call(`/v1/transmissions/${t.id}/printed`, { method: "POST", token: s.token })).status).toBe(204);
    const left = await env.DB.prepare("SELECT COUNT(*) AS n FROM transmissions WHERE id = ?").bind(t.id).first();
    expect(left).toEqual({ n: 0 });
  });

  it("sends no samples to any other machine", async () => {
    expect((await poll(await claim("Margot"))).status).toBe(204);
  });

  it("faxes itself, at the sending machine only", async () => {
    const a = await reviewMachine();
    const b = await reviewMachine();
    await printAll(a);
    await printAll(b);
    const sent = await send(a, [REVIEW], HTML);
    expect(sent.status).toBe(201);
    expect(sent.body.recipients).toEqual([{ to: REVIEW, status: 201 }]);
    const got = await printAll(a);
    expect(got.map((t) => t.html)).toEqual([HTML]);
    expect((await poll(b)).status).toBe(204);
  });

  it("cannot fax anyone else, and nobody else can fax it", async () => {
    const r = await reviewMachine();
    const margot = await claim("Margot");
    const out = await send(r, [margot.number], HTML);
    expect(out.status).toBe(403);
    expect(out.body).toEqual({ error: "review-only" });
    const into = await send(margot, [REVIEW], HTML);
    expect(into.status).toBe(404);
    expect(into.body).toMatchObject({ error: "unclaimed" });
    const byHandle = await send(margot, [`~${r.handle}`], HTML);
    expect(byHandle.status).toBe(404);
  });
});

describe("a fax in a message and the review account", () => {
  it("stays between reviewers, both ways", async () => {
    const secret = "r".repeat(43);
    const post = async (from: Machine) => {
      const id = crypto.randomUUID();
      const r = await call("/api/v1/faxes", {
        method: "POST",
        token: from.token,
        body: { id, html: HTML, photos: [], link: { secret, prints: 1 } },
      });
      expect(r.status).toBe(201);
      return `/api/v1/faxes/${id}/link`;
    };
    const headers = { "facsimile-secret": secret };
    const reviewer = await reviewMachine();
    const margot = await claim("Margot");

    const fromReview = await post(reviewer);
    expect((await call(fromReview, { headers })).status).toBe(404);
    expect((await call(fromReview, { method: "POST", token: margot.token, headers })).status).toBe(404);
    expect((await call(fromReview, { token: reviewer.token, headers })).status).toBe(200);

    const toReview = await post(margot);
    expect((await call(toReview, { method: "POST", token: reviewer.token, headers })).status).toBe(404);
  });
});
