// Telnyx Verify as the way codes are texted, against a stubbed fetch: nothing
// here reaches Telnyx.
import { createExecutionContext, env } from "cloudflare:test";
import { afterEach, describe, expect, it, vi } from "vitest";
import { MAX_WRONG } from "../src/codes";
import {
  DeliveryUncertain,
  VerifierBadDestination,
  VerifierBadNumber,
  VerifierLimited,
  VerifierUnavailable,
} from "../src/delivery";
import worker from "../src/index";
import { RESEND_MS } from "../src/phone-codes";
import { telnyxDelivery } from "../src/telnyx";
import { CODES_PER_ADDRESS, CODES_PER_NUMBER, CODES_PER_RANGE, CODES_PER_SESSION, verifierFor } from "../src/verify";
import { address, number, TELNYX, TWILIO, TWILIO_MESSAGING } from "./helpers";

interface Seen {
  url: string;
  method: string;
  headers: Record<string, string>;
  body: Record<string, unknown>;
}

const pending = (body: Record<string, unknown>) =>
  Response.json({
    data: { id: crypto.randomUUID(), type: "sms", record_type: "verification", status: "pending", ...body },
  });
const errors = (status: number, ...list: unknown[]) => Response.json({ errors: list }, { status });

// A fetch that records each request and answers as Telnyx does, unless `reply` answers it.
function stub(reply: (s: Seen) => Response | undefined | Promise<Response> = () => undefined) {
  const seen: Seen[] = [];
  const fetchFn = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const s = {
      url: String(input),
      method: init?.method ?? "GET",
      headers: Object.fromEntries(new Headers(init?.headers)),
      body: JSON.parse(String(init?.body)),
    };
    seen.push(s);
    return (await reply(s)) ?? pending(s.body);
  }) as typeof fetch;
  return { seen, fetchFn, codes: () => seen.map((s) => String(s.body.custom_code)) };
}

const adapter = (fetchFn: typeof fetch) =>
  telnyxDelivery({ apiKey: TELNYX.TELNYX_API_KEY, profileId: TELNYX.TELNYX_VERIFY_PROFILE_ID, fetchFn });
const verifier = (fetchFn: typeof fetch, settings: Record<string, string> = TELNYX) =>
  verifierFor({ DB: env.DB, ...settings }, fetchFn) as NonNullable<ReturnType<typeof verifierFor>>;
const age = (ms: number) =>
  env.DB.prepare("UPDATE phone_codes SET sent = sent - ?1, expires = expires - ?1").bind(ms).run();

afterEach(() => vi.restoreAllMocks());

describe("Telnyx Verify adapter", () => {
  it("sends our code as custom_code, good as long as ours, and holds nothing open", async () => {
    const { seen, fetchFn } = stub();
    const num = number();
    expect(await adapter(fetchFn).send(num, "082913")).toBeNull();
    expect(seen).toEqual([
      {
        url: "https://api.telnyx.com/v2/verifications/sms",
        method: "POST",
        headers: { authorization: `Bearer ${TELNYX.TELNYX_API_KEY}`, "content-type": "application/json" },
        body: {
          phone_number: num,
          verify_profile_id: TELNYX.TELNYX_VERIFY_PROFILE_ID,
          custom_code: "082913",
          timeout_secs: 600,
        },
      },
    ]);
    expect(adapter(fetchFn).close).toBeUndefined();
  });

  it.each([
    [400, "10002", VerifierBadNumber],
    [400, "10016", VerifierBadNumber],
    [400, "40001", VerifierBadNumber],
    [400, "40300", VerifierBadNumber],
    [400, "40309", VerifierBadDestination],
    [422, "40319", VerifierBadDestination],
    [429, "10011", VerifierLimited],
    [429, "99999", VerifierLimited],
    [400, "40049", VerifierLimited],
    [401, "10009", VerifierUnavailable],
    [403, "10010", VerifierUnavailable],
    [400, "10006", VerifierUnavailable],
    [403, "20012", VerifierUnavailable],
    [400, "40020", VerifierUnavailable],
    [400, "40333", VerifierUnavailable],
    [400, "99999", VerifierUnavailable],
    [400, "10007", DeliveryUncertain],
    [500, "10007", DeliveryUncertain],
    [408, "10008", DeliveryUncertain],
    [503, "10037", DeliveryUncertain],
  ])("%i with code %s", async (status, code, kind) => {
    const { seen, fetchFn } = stub(() => errors(status, { code, title: "x" }));
    await expect(adapter(fetchFn).send(number(), "482913")).rejects.toBeInstanceOf(kind);
    expect(seen).toHaveLength(1);
  });

  it("reads an error that points at the number, and a body that is not one", async () => {
    const send = (reply: () => Response) => adapter(stub(reply).fetchFn).send(number(), "482913");
    const pointed = () => errors(400, { code: "10015", title: "Bad Request", source: { pointer: "/phone_number" } });
    await expect(send(pointed)).rejects.toBeInstanceOf(VerifierBadNumber);
    for (const reply of [() => new Response("no", { status: 400 }), () => errors(400), () => errors(400, null)]) {
      await expect(send(reply)).rejects.toBeInstanceOf(VerifierUnavailable);
    }
  });

  it("is uncertain with no answer, or when the verification it made is in error", async () => {
    for (const reply of [() => Promise.reject(new TypeError("network")), () => pending({ status: "error" })]) {
      await expect(adapter(stub(reply).fetchFn).send(number(), "482913")).rejects.toBeInstanceOf(DeliveryUncertain);
    }
  });

  it("carries only Telnyx's code out of an error, and only when it is a number", async () => {
    const num = number();
    const failWith = (code: string) =>
      adapter(stub(() => errors(401, { code, title: num, detail: `${num} 482913` })).fetchFn)
        .send(num, "482913")
        .then(
          () => null,
          (e) => e as VerifierUnavailable,
        );
    expect((await failWith("10009"))?.providerCode).toBe("10009");
    const odd = await failWith(num);
    expect(odd?.providerCode).toBeNull();
    expect(`${odd?.message}${JSON.stringify(odd)}`).not.toContain(num.slice(1));
  });
});

describe("codes sent through Telnyx", () => {
  it("are checked here alone, once, and Telnyx hears nothing more", async () => {
    const { seen, fetchFn, codes } = stub();
    const v = verifier(fetchFn);
    const num = number();
    expect(await v.start(num)).toBe("sent");
    const code = codes()[0] as string;
    expect(code).toMatch(/^[0-9]{6}$/);
    expect(await v.check(num, code)).toBe(true);
    expect(await v.check(num, code)).toBe(false);
    await v.settle(num);
    expect(seen).toHaveLength(1);
  });

  it(`die at the ${MAX_WRONG}th wrong guess`, async () => {
    const { fetchFn, codes } = stub();
    const v = verifier(fetchFn);
    const num = number();
    await v.start(num);
    const code = codes()[0] as string;
    await Promise.all(Array.from({ length: MAX_WRONG }, () => v.check(num, code === "000000" ? "000001" : "000000")));
    expect(await v.check(num, code)).toBe(false);
  });

  it("are not sent twice at once, and a later one replaces the first", async () => {
    const { fetchFn, codes } = stub();
    const v = verifier(fetchFn);
    const num = number();
    const results = await Promise.all(Array.from({ length: 5 }, () => v.start(num)));
    expect(results.filter((r) => r === "sent")).toHaveLength(1);
    expect(codes()).toHaveLength(1);
    await age(RESEND_MS);
    expect(await v.start(num)).toBe("sent");
    const [first, second] = codes() as [string, string];
    if (first !== second) expect(await v.check(num, first)).toBe(false);
    expect(await v.check(num, second)).toBe(true);
  });

  it("stay good when the text may have gone, and are dropped when it was refused", async () => {
    const lost = stub(() => Promise.reject(new TypeError("network")));
    const v = verifier(lost.fetchFn);
    const num = number();
    expect(await v.start(num)).toBe("uncertain");
    expect(await v.start(num)).toBe("repeat");
    expect(lost.seen).toHaveLength(1);
    expect(await v.check(num, lost.codes()[0] as string)).toBe(true);

    const refused = stub(() => errors(401, { code: "10009", title: "x" }));
    const other = number();
    await expect(verifier(refused.fetchFn).start(other)).rejects.toBeInstanceOf(VerifierUnavailable);
    expect(await v.check(other, refused.codes()[0] as string)).toBe(false);
  });

  it("are good after a change to Twilio, and Twilio's after a change to Telnyx", async () => {
    for (const twilio of [TWILIO, TWILIO_MESSAGING]) {
      const { fetchFn, codes } = stub();
      const num = number();
      await verifier(fetchFn).start(num);
      expect(await verifier(fetchFn, twilio).check(num, codes()[0] as string)).toBe(true);

      let form = new URLSearchParams();
      const twilioFetch = (async (_url: unknown, init?: RequestInit) => {
        form = new URLSearchParams(String(init?.body));
        return Response.json({ sid: "VE1" }, { status: 201 });
      }) as typeof fetch;
      const back = number();
      await verifier(twilioFetch, twilio).start(back);
      const code = (form.get("CustomCode") ?? /#([0-9]{6})$/.exec(form.get("Body") ?? "")?.[1]) as string;
      expect(await verifier(fetchFn).check(back, code)).toBe(true);
    }
  });
});

describe("asking for a code with SMS_DELIVERY telnyx-verify", () => {
  const ask = (body: Record<string, unknown>, ip = address(), overrides: Record<string, string> = {}) =>
    worker.fetch(
      new Request("https://facsimile.test/api/v1/verifications", {
        method: "POST",
        headers: { "content-type": "application/json", "cf-connecting-ip": ip },
        body: JSON.stringify(body),
      }) as Parameters<typeof worker.fetch>[0],
      { ...env, ...TELNYX, ...overrides },
      createExecutionContext(),
    );
  const telnyx = (reply?: Parameters<typeof stub>[0]) => {
    const s = stub(reply);
    vi.spyOn(globalThis, "fetch").mockImplementation(s.fetchFn);
    return s;
  };

  it("texts the US, Australia and Japan", async () => {
    const { seen } = telnyx();
    for (const num of ["+14155550142", "+61412345678", "+819012345678"]) {
      expect((await ask({ number: num })).status, num).toBe(202);
    }
    expect(seen.map((s) => s.body.phone_number)).toEqual(["+14155550142", "+61412345678", "+819012345678"]);
  });

  it("answers 400 unsupported-destination for anywhere else, sends nothing and counts nothing", async () => {
    const { seen } = telnyx();
    const count = () => env.DB.prepare("SELECT COUNT(*) AS n FROM verification_requests").first<{ n: number }>();
    const before = await count();
    for (const num of ["+16045550142", "+17875550142", "+442071838750", "+18765550142", "+61212345678"]) {
      const r = await ask({ number: num });
      expect(r.status, num).toBe(400);
      expect(await r.json()).toEqual({ error: "unsupported-destination" });
    }
    expect(seen).toHaveLength(0);
    expect(await count()).toEqual(before);
  });

  it.each([
    [errors(400, { code: "40309", title: "x" }), 400, "unsupported-destination"],
    [errors(400, { code: "10002", title: "x" }), 400, "bad-number"],
    [errors(429, { code: "10011", title: "x" }), 429, "too-many-requests"],
    [errors(401, { code: "10009", title: "x" }), 503, "verification-unavailable"],
    [errors(400, { code: "40333", title: "x" }), 503, "verification-unavailable"],
  ])("turns a refusal into our own error, and does not try Twilio", async (reply, status, error) => {
    const { seen } = telnyx(() => reply.clone());
    const r = await ask({ number: number() }, address(), {
      ...TWILIO,
      TWILIO_FROM: TWILIO_MESSAGING.TWILIO_FROM,
      SMS_DELIVERY: "telnyx-verify",
    });
    expect(r.status).toBe(status);
    expect(await r.json()).toEqual({ error });
    expect(seen.map((s) => new URL(s.url).host)).toEqual(["api.telnyx.com"]);
  });

  it("answers 503 without the key or the profile, and sends nothing though Twilio is set up", async () => {
    const { seen } = telnyx();
    for (const name of ["TELNYX_API_KEY", "TELNYX_VERIFY_PROFILE_ID"]) {
      const r = await ask({ number: number() }, address(), { ...TWILIO, SMS_DELIVERY: "telnyx-verify", [name]: "" });
      expect(r.status).toBe(503);
    }
    expect(seen).toHaveLength(0);
  });

  it("holds every limit before Telnyx is called", async () => {
    const { seen } = telnyx();
    const session = crypto.randomUUID();
    const ip = address();
    const repeated = number();
    const cases: [number, (i: number) => Promise<Response>][] = [
      [CODES_PER_SESSION, () => ask({ number: number(), session })],
      [CODES_PER_ADDRESS, () => ask({ number: number() }, ip)],
      [CODES_PER_RANGE, (i) => ask({ number: `+6149876${String(i).padStart(4, "0")}` })],
      [
        CODES_PER_NUMBER,
        async () => {
          await age(RESEND_MS);
          return ask({ number: repeated });
        },
      ],
    ];
    for (const [max, request] of cases) {
      const before = seen.length;
      for (let i = 0; i < max; i++) expect((await request(i)).status).toBe(202);
      expect((await request(max)).status).toBe(429);
      expect(seen.length - before).toBe(max);
    }
    const sent = seen.length;
    expect((await ask({ number: number() }, address(), { TEXTS_PER_DAY: String(sent) })).status).toBe(503);
    expect(seen).toHaveLength(sent);
  });

  it("logs no number, code or secret", async () => {
    const lines: string[] = [];
    for (const m of ["log", "info", "warn", "error", "debug"] as const) {
      vi.spyOn(console, m).mockImplementation((...a: unknown[]) => void lines.push(a.map(String).join(" ")));
    }
    const nums = [number(), number(), number()];
    const replies = [
      undefined,
      (s: Seen) => errors(401, { code: "10009", title: "x", detail: JSON.stringify(s.body) }),
      () => errors(500),
    ];
    const codes: string[] = [];
    for (const [i, num] of nums.entries()) {
      const s = telnyx(replies[i]);
      await ask({ number: num });
      codes.push(...s.codes());
      vi.mocked(globalThis.fetch).mockRestore();
    }
    const all = lines.join("\n");
    expect(all).toContain('"error":"10009"');
    expect(codes).toHaveLength(3);
    for (const secret of [
      ...nums.map((n) => n.slice(1)),
      ...codes.map((c) => `"${c}"`),
      TELNYX.TELNYX_API_KEY,
      TELNYX.TELNYX_VERIFY_PROFILE_ID,
      TELNYX.CODE_KEY,
    ]) {
      expect(all).not.toContain(secret);
    }
  });
});
