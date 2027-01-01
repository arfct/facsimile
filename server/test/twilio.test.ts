// The Twilio adapters and the codes behind them, against a stubbed fetch:
// nothing here reaches Twilio.
import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { CODE_TTL_MS, MAX_WRONG } from "../src/codes";
import {
  codeText,
  type Delivery,
  DeliveryUncertain,
  messagingDelivery,
  UNKNOWN_REF,
  VerifierBadDestination,
  VerifierBadNumber,
  VerifierLimited,
  VerifierUnavailable,
  verifyDelivery,
} from "../src/delivery";
import { PhoneCodes, RESEND_MS } from "../src/phone-codes";
import { devVerifier, missingSettings, smsVerifier, verifierFor } from "../src/verify";
import { number, TELNYX, TWILIO, TWILIO_MESSAGING } from "./helpers";

const SID = TWILIO.TWILIO_ACCOUNT_SID;
const TOKEN = TWILIO.TWILIO_AUTH_TOKEN;
const SERVICE = TWILIO.TWILIO_VERIFY_SERVICE_SID;
const FROM = TWILIO_MESSAGING.TWILIO_FROM;
const VERIFICATIONS = `https://verify.twilio.com/v2/Services/${SERVICE}/Verifications`;

interface Seen {
  url: string;
  method: string;
  auth: string | null;
  type: string | null;
  form: Record<string, string>;
}

// A fetch that records each request. Each text opens a new verification (VE1,
// VE2, ...) unless `reply` answers it.
function stub(reply: (s: Seen) => Response | undefined | Promise<Response> = () => undefined) {
  const seen: Seen[] = [];
  let opened = 0;
  const fetchFn = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const headers = new Headers(init?.headers);
    const s = {
      url: String(input),
      method: init?.method ?? "GET",
      auth: headers.get("authorization"),
      type: headers.get("content-type"),
      form: Object.fromEntries(new URLSearchParams(String(init?.body ?? ""))),
    };
    seen.push(s);
    const answer = await reply(s);
    if (answer) return answer;
    if (s.form.Status) return Response.json({ status: s.form.Status });
    opened += 1;
    return Response.json({ sid: `VE${opened}`, status: "pending" }, { status: 201 });
  }) as typeof fetch;
  const texts = () => seen.filter((s) => s.form.To);
  const closes = () => seen.filter((s) => s.form.Status).map((s) => [s.url.split("/").pop(), s.form.Status]);
  return { seen, fetchFn, texts, closes };
}

const isUpdate = (s: Seen) => s.form.Status !== undefined;
const codeOf = (s: Seen | undefined) => (s?.form.CustomCode ?? /#([0-9]{6})$/.exec(s?.form.Body ?? "")?.[1]) as string;
const wrongFor = (code: string) => (code === "000000" ? "000001" : "000000");

const viaVerify = (fetchFn: typeof fetch) =>
  verifyDelivery({ accountSid: SID, authToken: TOKEN, serviceSid: SERVICE, fetchFn });
const viaMessaging = (fetchFn: typeof fetch) =>
  messagingDelivery({ accountSid: SID, authToken: TOKEN, from: FROM, fetchFn });
const codes = (key = TWILIO.CODE_KEY) => new PhoneCodes(env.DB, key);
const verifier = (delivery: Delivery) => smsVerifier(codes(), delivery);

// Makes every code older, as if `ms` had passed.
const age = (ms: number) =>
  env.DB.prepare("UPDATE phone_codes SET sent = sent - ?1, expires = expires - ?1").bind(ms).run();

describe("Twilio Verify adapter", () => {
  it("sends our code as CustomCode and returns the verification's ID", async () => {
    const { seen, fetchFn } = stub();
    const num = number();
    expect(await viaVerify(fetchFn).send(num, "482913")).toBe("VE1");
    expect(seen).toEqual([
      {
        url: VERIFICATIONS,
        method: "POST",
        auth: `Basic ${btoa(`${SID}:${TOKEN}`)}`,
        type: "application/x-www-form-urlencoded",
        form: { To: num, Channel: "sms", CustomCode: "482913" },
      },
    ]);
  });

  it("closes a verification by its ID, or by the number when the ID is unknown", async () => {
    const { seen, fetchFn } = stub();
    const num = number();
    await viaVerify(fetchFn).close?.(num, "VE9", "approved");
    await viaVerify(fetchFn).close?.(num, UNKNOWN_REF, "canceled");
    expect(seen.map((s) => [s.url, s.form])).toEqual([
      [`${VERIFICATIONS}/VE9`, { Status: "approved" }],
      [`${VERIFICATIONS}/${encodeURIComponent(num)}`, { Status: "canceled" }],
    ]);
  });

  it("takes 404 as closed already, and any other failure as unavailable", async () => {
    const close = (status: number) =>
      viaVerify(stub(() => Response.json({}, { status })).fetchFn).close?.(number(), "VE9", "canceled");
    await expect(close(404)).resolves.toBeUndefined();
    for (const status of [401, 429, 500]) await expect(close(status)).rejects.toBeInstanceOf(VerifierUnavailable);
  });
});

describe("Twilio Programmable Messaging adapter", () => {
  it("texts the code from our number and holds nothing open", async () => {
    const { seen, fetchFn } = stub();
    const num = number();
    expect(await viaMessaging(fetchFn).send(num, "482913")).toBeNull();
    expect(seen[0]?.url).toBe(`https://api.twilio.com/2010-04-01/Accounts/${SID}/Messages.json`);
    expect(seen[0]?.auth).toBe(`Basic ${btoa(`${SID}:${TOKEN}`)}`);
    expect(seen[0]?.form).toEqual({ To: num, From: FROM, Body: codeText("482913") });
    expect(viaMessaging(fetchFn).close).toBeUndefined();
  });

  it("the text is one GSM-7 segment and ends with the domain-bound code line", () => {
    const t = codeText("482913");
    expect(t.length).toBeLessThanOrEqual(160);
    expect(t).toMatch(/^[A-Za-z0-9 .,@#\n]+$/);
    expect(t.endsWith("\n@facsimile.fyi #482913")).toBe(true);
  });
});

describe.each([
  ["verify", viaVerify],
  ["messaging", viaMessaging],
] as const)("refusals through %s", (_name, via) => {
  const sendWith = (status: number, code?: number) =>
    via(stub(() => Response.json({ code }, { status })).fetchFn).send(number(), "482913");

  it.each([
    [400, 21211, VerifierBadNumber],
    [400, 21614, VerifierBadNumber],
    [400, 21408, VerifierBadDestination],
    [400, 21610, VerifierBadNumber],
    [400, 60200, VerifierBadNumber],
    [403, 60205, VerifierBadNumber],
    [403, 60605, VerifierBadDestination],
    [400, 21212, VerifierUnavailable],
    [400, 21606, VerifierUnavailable],
    [400, 21608, VerifierUnavailable],
    [400, 21659, VerifierUnavailable],
    [401, 20003, VerifierUnavailable],
    [403, 60204, VerifierUnavailable],
    [403, 60410, VerifierUnavailable],
    [429, 20429, VerifierLimited],
    [429, 60203, VerifierLimited],
    [429, 60212, VerifierLimited],
    [500, undefined, DeliveryUncertain],
    [503, undefined, DeliveryUncertain],
  ])("%i with code %s", async (status, code, kind) => {
    await expect(sendWith(status, code)).rejects.toBeInstanceOf(kind);
  });

  it("no answer is uncertain", async () => {
    const { fetchFn } = stub(() => {
      throw new TypeError("network");
    });
    await expect(via(fetchFn).send(number(), "482913")).rejects.toBeInstanceOf(DeliveryUncertain);
  });
});

describe("codes", () => {
  it("are checked here, right once, never for another number", async () => {
    const { fetchFn, texts, seen } = stub();
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    expect(await v.start(num)).toBe("sent");
    const code = codeOf(texts()[0]);
    expect(code).toMatch(/^[0-9]{6}$/);
    expect(await v.check(number(), code)).toBe(false);
    expect(await v.check(num, code)).toBe(true);
    expect(await v.check(num, code)).toBe(false);
    expect(seen).toHaveLength(1);
  });

  it("are used once when two claims race", async () => {
    const { fetchFn, texts } = stub();
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    await v.start(num);
    const code = codeOf(texts()[0]);
    const results = await Promise.all(Array.from({ length: 5 }, () => v.check(num, code)));
    expect(results.filter(Boolean)).toHaveLength(1);
  });

  it(`die at the ${MAX_WRONG}th wrong guess, made in turn or at once`, async () => {
    for (const atOnce of [false, true]) {
      const { fetchFn, texts } = stub();
      const v = verifier(viaVerify(fetchFn));
      const num = number();
      await v.start(num);
      const code = codeOf(texts()[0]);
      const guess = () => v.check(num, wrongFor(code));
      if (atOnce) await Promise.all(Array.from({ length: MAX_WRONG }, guess));
      else for (let i = 0; i < MAX_WRONG; i++) expect(await guess()).toBe(false);
      expect(await v.check(num, code)).toBe(false);
    }
  });

  it("the right guess is too late behind a crowd of wrong ones", async () => {
    const { fetchFn, texts } = stub();
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    await v.start(num);
    const code = codeOf(texts()[0]);
    const guesses = [...Array<string>(20).fill(wrongFor(code)), code];
    expect(await Promise.all(guesses.map((g) => v.check(num, g)))).not.toContain(true);
  });

  it("take one guess fewer, and expire", async () => {
    const { fetchFn, texts } = stub();
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    await v.start(num);
    for (let i = 1; i < MAX_WRONG; i++) await v.check(num, wrongFor(codeOf(texts()[0])));
    expect(await v.check(num, codeOf(texts()[0]))).toBe(true);

    const late = number();
    await v.start(late);
    await age(CODE_TTL_MS);
    expect(await v.check(late, codeOf(texts()[1]))).toBe(false);
  });

  it("are kept as keyed hashes: no number, no code, and useless under another key", async () => {
    const { fetchFn, texts } = stub();
    const num = number();
    await verifier(viaVerify(fetchFn)).start(num);
    const code = codeOf(texts()[0]);
    const key = await codes().keyFor(num);
    const row = await env.DB.prepare("SELECT key, code_hash FROM phone_codes WHERE key = ?")
      .bind(key)
      .first<{ key: string; code_hash: string }>();
    expect(row?.key).toMatch(/^[0-9a-f]{64}$/);
    expect(row?.code_hash).toMatch(/^[0-9a-f]{64}$/);
    const digest = async (s: string) =>
      [...new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)))]
        .map((b) => b.toString(16).padStart(2, "0"))
        .join("");
    expect([await digest(num), await digest(`phone:${num}`)]).not.toContain(key);
    expect(row?.code_hash).not.toBe(await digest(`code:${key}:${code}`));
    expect(await codes("another-key-of-32-characters-or-more").keyFor(num)).not.toBe(key);
  });
});

describe("sending again", () => {
  it(`sends nothing within ${RESEND_MS / 1000} seconds, and the code still works`, async () => {
    const { fetchFn, texts } = stub();
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    await v.start(num);
    expect(await v.isRecent(num)).toBe(true);
    expect(await v.start(num)).toBe("repeat");
    expect(texts()).toHaveLength(1);
    expect(await v.check(num, codeOf(texts()[0]))).toBe(true);
  });

  it("sends one text when requests race", async () => {
    const { fetchFn, texts } = stub();
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    const results = await Promise.all(Array.from({ length: 5 }, () => v.start(num)));
    expect(results.filter((r) => r === "sent")).toHaveLength(1);
    expect(texts()).toHaveLength(1);
    expect(await v.check(num, codeOf(texts()[0]))).toBe(true);
  });

  it("later, cancels the open verification first, then replaces the code", async () => {
    const { seen, fetchFn, texts, closes } = stub();
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    await v.start(num);
    await age(RESEND_MS);
    expect(await v.start(num)).toBe("sent");
    expect(seen.map(isUpdate)).toEqual([false, true, false]);
    expect(closes()).toEqual([["VE1", "canceled"]]);
    const [first, second] = texts().map(codeOf) as [string, string];
    if (first !== second) expect(await v.check(num, first)).toBe(false);
    expect(await v.check(num, second)).toBe(true);
  });

  it("sends nothing when the cancel fails, and the old code still works", async () => {
    const { fetchFn, texts } = stub((s) => (isUpdate(s) ? Response.json({}, { status: 500 }) : undefined));
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    await v.start(num);
    await age(RESEND_MS);
    await expect(v.start(num)).rejects.toBeInstanceOf(VerifierUnavailable);
    expect(texts()).toHaveLength(1);
    expect(await v.check(num, codeOf(texts()[0]))).toBe(true);
  });

  it("cancels a verification whose code died of wrong guesses", async () => {
    const { fetchFn, texts, closes } = stub();
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    await v.start(num);
    for (let i = 0; i < MAX_WRONG; i++) await v.check(num, wrongFor(codeOf(texts()[0])));
    expect(await v.start(num)).toBe("sent");
    expect(closes()).toEqual([["VE1", "canceled"]]);
  });
});

describe("delivery errors", () => {
  it("keeps the code when the text may have gone, sends no second one, then cancels by number", async () => {
    for (const fail of [() => Response.json({}, { status: 500 }), () => Promise.reject(new TypeError("network"))]) {
      let failing = true;
      const { fetchFn, texts, closes } = stub(() => (failing ? fail() : undefined));
      const v = verifier(viaVerify(fetchFn));
      const num = number();
      expect(await v.start(num)).toBe("uncertain");
      expect(await v.start(num)).toBe("repeat");
      expect(texts()).toHaveLength(1);
      failing = false;
      await age(RESEND_MS);
      expect(await v.start(num)).toBe("sent");
      expect(closes()).toEqual([[encodeURIComponent(num), "canceled"]]);

      failing = true;
      const other = number();
      expect(await v.start(other)).toBe("uncertain");
      expect(await v.check(other, codeOf(texts().at(-1)))).toBe(true);
    }
  });

  it("leaves no code after a refusal, and lets another be asked for at once", async () => {
    let refuse = true;
    const { fetchFn, texts } = stub(() => (refuse ? Response.json({ code: 20003 }, { status: 401 }) : undefined));
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    await expect(v.start(num)).rejects.toBeInstanceOf(VerifierUnavailable);
    expect(await v.check(num, codeOf(texts()[0]))).toBe(false);
    refuse = false;
    expect(await v.start(num)).toBe("sent");
    expect(await v.check(num, codeOf(texts()[1]))).toBe(true);
  });
});

describe("telling Verify how it ended", () => {
  it("reports a good code as approved, once", async () => {
    const { fetchFn, texts, closes } = stub();
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    await v.start(num);
    await v.check(num, codeOf(texts()[0]));
    await v.settle(num);
    await v.settle(num);
    expect(closes()).toEqual([["VE1", "approved"]]);
    // A second phone on the number asks at once: nothing is left to cancel.
    expect(await v.start(num)).toBe("sent");
    expect(closes()).toHaveLength(1);
  });

  it("never fails the claim, and the next code cancels what was left open", async () => {
    let down = true;
    const { fetchFn, texts, closes } = stub((s) =>
      isUpdate(s) && down ? Response.json({}, { status: 500 }) : undefined,
    );
    const v = verifier(viaVerify(fetchFn));
    const num = number();
    await v.start(num);
    await v.check(num, codeOf(texts()[0]));
    await expect(v.settle(num)).resolves.toBeUndefined();
    down = false;
    expect(await v.start(num)).toBe("sent");
    expect(closes().at(-1)).toEqual(["VE1", "canceled"]);
  });
});

describe("changing SMS_DELIVERY", () => {
  it("a code sent by either adapter is good under the other", async () => {
    const pairs = [
      [TWILIO, TWILIO_MESSAGING],
      [TWILIO_MESSAGING, TWILIO],
    ] as const;
    for (const [before, after] of pairs) {
      const { fetchFn, texts } = stub();
      const num = number();
      await verifierFor({ DB: env.DB, ...before }, fetchFn)?.start(num);
      const now = verifierFor({ DB: env.DB, ...after }, fetchFn);
      const code = codeOf(texts()[0]);
      expect(await now?.check(num, wrongFor(code))).toBe(false);
      expect(await now?.check(num, code)).toBe(true);
      await now?.settle(num);
      expect(texts()).toHaveLength(1);
    }
  });
});

describe("choosing a verifier", () => {
  it("follows SMS_DELIVERY even when all are set up, and never tries another", async () => {
    const all = { DB: env.DB, ...TELNYX, ...TWILIO, TWILIO_FROM: FROM };
    for (const [SMS_DELIVERY, host] of [
      ["twilio-verify", "verify.twilio.com"],
      ["twilio-messaging", "api.twilio.com"],
      ["telnyx-verify", "api.telnyx.com"],
    ] as const) {
      const { seen, fetchFn } = stub(() => Response.json({}, { status: 500 }));
      await verifierFor({ ...all, SMS_DELIVERY }, fetchFn)?.start(number());
      expect(seen.map((s) => new URL(s.url).host)).toEqual([host]);
    }
  });

  it("is none, naming what is missing, until everything SMS_DELIVERY needs is set", () => {
    const cases: [Record<string, string>, string[]][] = [
      [{ CODE_KEY: "" }, ["CODE_KEY"]],
      [{ CODE_KEY: "short" }, ["CODE_KEY"]],
      [{ TWILIO_AUTH_TOKEN: "" }, ["TWILIO_AUTH_TOKEN"]],
      [{ TWILIO_VERIFY_SERVICE_SID: "" }, ["TWILIO_VERIFY_SERVICE_SID"]],
      [{ SMS_DELIVERY: "twilio-messaging" }, ["TWILIO_FROM"]],
      [{ SMS_DELIVERY: "telnyx-verify" }, ["TELNYX_API_KEY", "TELNYX_VERIFY_PROFILE_ID"]],
      [{ SMS_DELIVERY: "pigeon" }, ["SMS_DELIVERY"]],
      [{ SMS_DELIVERY: "" }, ["SMS_DELIVERY"]],
    ];
    expect(missingSettings(TWILIO)).toEqual([]);
    for (const [change, missing] of cases) {
      const settings = { ...TWILIO, ...change };
      expect(missingSettings(settings)).toEqual(missing);
      expect(verifierFor({ DB: env.DB, ...settings })).toBeNull();
    }
  });

  it("takes the dev code only without any provider's secrets", async () => {
    const dev = verifierFor({ DB: env.DB, VERIFY_DEV_CODE: "000000", TWILIO_ACCOUNT_SID: SID });
    expect(await dev?.check(number(), "000000")).toBe(true);
    expect(await dev?.check(number(), "000001")).toBe(false);
    for (const settings of [TWILIO, TWILIO_MESSAGING, TELNYX]) {
      const real = verifierFor({ DB: env.DB, ...settings, VERIFY_DEV_CODE: "000000" });
      expect(await real?.check(number(), "000000")).toBe(false);
      expect(verifierFor({ DB: env.DB, ...settings, CODE_KEY: "", VERIFY_DEV_CODE: "000000" })).toBeNull();
    }
    expect(verifierFor({ DB: env.DB })).toBeNull();
  });

  it("dev verifier sends nothing", async () => {
    await expect(devVerifier("000000").start(number())).resolves.toBe("sent");
  });
});
