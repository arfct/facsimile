import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { CODE_TTL_MS, MAX_WRONG } from "../src/codes";
import {
  codeText,
  devVerifier,
  twilioVerifier,
  VerifierBadNumber,
  VerifierLimited,
  VerifierUnavailable,
  verifierFor,
} from "../src/verify";
import { number } from "./helpers";

const SID = "AC00000000000000000000000000000000";
const TOKEN = "test-auth-token";
const FROM = "+18005550100";

interface Seen {
  url: string;
  method: string;
  auth: string | null;
  type: string | null;
  form: URLSearchParams;
}

// A fetch that records each request and answers with `reply`.
function stub(reply: () => Response | Promise<Response> = () => Response.json({ status: "queued" }, { status: 201 })) {
  const seen: Seen[] = [];
  const fetchFn = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const headers = new Headers(init?.headers);
    seen.push({
      url: String(input),
      method: init?.method ?? "GET",
      auth: headers.get("authorization"),
      type: headers.get("content-type"),
      form: new URLSearchParams(String(init?.body ?? "")),
    });
    return reply();
  }) as typeof fetch;
  return { seen, fetchFn };
}

const codeOf = (s: Seen) => /#([0-9]{6})$/.exec(s.form.get("Body") ?? "")?.[1] as string;

describe("Twilio Messaging client", () => {
  it("texts a code it made, from our number, with Basic auth and a form body", async () => {
    const { seen, fetchFn } = stub();
    const num = number();
    await twilioVerifier(env.DB, SID, TOKEN, FROM, fetchFn).start(num);
    expect(seen).toHaveLength(1);
    const s = seen[0] as Seen;
    expect(s.url).toBe(`https://api.twilio.com/2010-04-01/Accounts/${SID}/Messages.json`);
    expect(s.method).toBe("POST");
    expect(s.auth).toBe(`Basic ${btoa(`${SID}:${TOKEN}`)}`);
    expect(s.type).toBe("application/x-www-form-urlencoded");
    const code = codeOf(s);
    expect(Object.fromEntries(s.form)).toEqual({ To: num, From: FROM, Body: codeText(code) });
  });

  it("the text is one GSM-7 segment and ends with the domain-bound code line", () => {
    const t = codeText("482913");
    expect(t.length).toBeLessThanOrEqual(160);
    expect(t).toMatch(/^[A-Za-z0-9 .,@#\n]+$/);
    expect(t.endsWith("\n@facsimile.fyi #482913")).toBe(true);
  });

  it("checks the code itself: right once, never for another number", async () => {
    const { seen, fetchFn } = stub();
    const v = twilioVerifier(env.DB, SID, TOKEN, FROM, fetchFn);
    const num = number();
    await v.start(num);
    const code = codeOf(seen[0] as Seen);
    expect(await v.check(number(), code)).toBe(false);
    expect(await v.check(num, code)).toBe(true);
    expect(await v.check(num, code)).toBe(false);
    expect(seen).toHaveLength(1);
  });

  it("a new code replaces the old one", async () => {
    const { seen, fetchFn } = stub();
    const v = twilioVerifier(env.DB, SID, TOKEN, FROM, fetchFn);
    const num = number();
    await v.start(num);
    await v.start(num);
    const [first, second] = seen.map(codeOf) as [string, string];
    if (first !== second) expect(await v.check(num, first)).toBe(false);
    expect(await v.check(num, second)).toBe(true);
  });

  it(`kills the code at the ${MAX_WRONG}th wrong guess, and after ${CODE_TTL_MS / 60000} minutes`, async () => {
    const { seen, fetchFn } = stub();
    const v = twilioVerifier(env.DB, SID, TOKEN, FROM, fetchFn);
    const num = number();
    await v.start(num);
    const code = codeOf(seen[0] as Seen);
    const wrong = code === "000000" ? "000001" : "000000";
    for (let i = 0; i < MAX_WRONG; i++) expect(await v.check(num, wrong)).toBe(false);
    expect(await v.check(num, code)).toBe(false);

    const late = number();
    await v.start(late);
    await env.DB.prepare("UPDATE email_codes SET expires = 0").run();
    expect(await v.check(late, codeOf(seen[1] as Seen))).toBe(false);
  });

  it("throws unavailable for bad credentials, outages and network errors", async () => {
    for (const status of [401, 403, 500, 503]) {
      const { fetchFn } = stub(() => Response.json({}, { status }));
      await expect(twilioVerifier(env.DB, SID, TOKEN, FROM, fetchFn).start(number())).rejects.toBeInstanceOf(
        VerifierUnavailable,
      );
    }
    const { fetchFn } = stub(() => {
      throw new TypeError("network");
    });
    await expect(twilioVerifier(env.DB, SID, TOKEN, FROM, fetchFn).start(number())).rejects.toBeInstanceOf(
      VerifierUnavailable,
    );
  });

  it("maps a refused number to bad-number, our sender's faults to unavailable, and 429 to limited", async () => {
    for (const code of [21211, 21614, 21408, 21610]) {
      const { fetchFn } = stub(() => Response.json({ code }, { status: 400 }));
      await expect(
        twilioVerifier(env.DB, SID, TOKEN, FROM, fetchFn).start(number()),
        String(code),
      ).rejects.toBeInstanceOf(VerifierBadNumber);
    }
    for (const code of [21212, 21606, 21659]) {
      const { fetchFn } = stub(() => Response.json({ code }, { status: 400 }));
      await expect(
        twilioVerifier(env.DB, SID, TOKEN, FROM, fetchFn).start(number()),
        String(code),
      ).rejects.toBeInstanceOf(VerifierUnavailable);
    }
    const { fetchFn } = stub(() => Response.json({ code: 20429 }, { status: 429 }));
    await expect(twilioVerifier(env.DB, SID, TOKEN, FROM, fetchFn).start(number())).rejects.toBeInstanceOf(
      VerifierLimited,
    );
  });

  it("a failed send leaves no code to guess", async () => {
    const num = number();
    const failing = twilioVerifier(env.DB, SID, TOKEN, FROM, stub(() => Response.json({}, { status: 500 })).fetchFn);
    await expect(failing.start(num)).rejects.toBeInstanceOf(VerifierUnavailable);
    const n = await env.DB.prepare("SELECT COUNT(*) AS n FROM email_codes").first<{ n: number }>();
    const { seen, fetchFn } = stub();
    const ok = twilioVerifier(env.DB, SID, TOKEN, FROM, fetchFn);
    await ok.start(num);
    const after = await env.DB.prepare("SELECT COUNT(*) AS n FROM email_codes").first<{ n: number }>();
    expect((after?.n ?? 0) - (n?.n ?? 0)).toBe(1);
    expect(await ok.check(num, codeOf(seen[0] as Seen))).toBe(true);
  });
});

describe("choosing a verifier", () => {
  it("prefers Twilio, falls back to the dev code, else none", async () => {
    const { seen, fetchFn } = stub();
    const num = number();
    const twilio = verifierFor(
      { DB: env.DB, TWILIO_ACCOUNT_SID: SID, TWILIO_AUTH_TOKEN: TOKEN, TWILIO_FROM: FROM, VERIFY_DEV_CODE: "000000" },
      fetchFn,
    );
    await twilio?.start(num);
    expect(seen).toHaveLength(1);
    if (codeOf(seen[0] as Seen) !== "000000") expect(await twilio?.check(num, "000000")).toBe(false);

    const dev = verifierFor({ DB: env.DB, VERIFY_DEV_CODE: "000000", TWILIO_ACCOUNT_SID: SID }, fetchFn);
    expect(await dev?.check(num, "000000")).toBe(true);
    expect(await dev?.check(num, "000001")).toBe(false);
    expect(seen).toHaveLength(1);

    expect(verifierFor({ DB: env.DB })).toBeNull();
    expect(verifierFor({ DB: env.DB, VERIFY_DEV_CODE: "" })).toBeNull();
  });

  it("dev verifier sends nothing", async () => {
    await expect(devVerifier("000000").start(number())).resolves.toBeUndefined();
  });
});
