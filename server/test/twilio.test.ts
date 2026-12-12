import { describe, expect, it } from "vitest";
import {
  devVerifier,
  twilioVerifier,
  VerifierBadNumber,
  VerifierLimited,
  VerifierUnavailable,
  verifierFor,
} from "../src/verify";

const SID = "AC00000000000000000000000000000000";
const TOKEN = "test-auth-token";
const SERVICE = "VA00000000000000000000000000000000";
const NUM = "+14155550142";

interface Seen {
  url: string;
  method: string;
  auth: string | null;
  type: string | null;
  form: URLSearchParams;
}

// A fetch that records each request and answers with `reply`.
function stub(reply: () => Response | Promise<Response>) {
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

describe("Twilio Verify client", () => {
  it("asks for a code by SMS with Basic auth and a form body", async () => {
    const { seen, fetchFn } = stub(() => Response.json({ status: "pending" }, { status: 201 }));
    await twilioVerifier(SID, TOKEN, SERVICE, fetchFn).start(NUM);
    expect(seen).toHaveLength(1);
    const s = seen[0] as Seen;
    expect(s.url).toBe(`https://verify.twilio.com/v2/Services/${SERVICE}/Verifications`);
    expect(s.method).toBe("POST");
    expect(s.auth).toBe(`Basic ${btoa(`${SID}:${TOKEN}`)}`);
    expect(s.type).toBe("application/x-www-form-urlencoded");
    expect(Object.fromEntries(s.form)).toEqual({ To: NUM, Channel: "sms" });
  });

  it("checks a code and is true only when approved", async () => {
    let status = "approved";
    const { seen, fetchFn } = stub(() => Response.json({ status }));
    const v = twilioVerifier(SID, TOKEN, SERVICE, fetchFn);
    expect(await v.check(NUM, "482913")).toBe(true);
    const s = seen[0] as Seen;
    expect(s.url).toBe(`https://verify.twilio.com/v2/Services/${SERVICE}/VerificationCheck`);
    expect(s.auth).toBe(`Basic ${btoa(`${SID}:${TOKEN}`)}`);
    expect(Object.fromEntries(s.form)).toEqual({ To: NUM, Code: "482913" });
    status = "pending";
    expect(await v.check(NUM, "000001")).toBe(false);
    status = "canceled";
    expect(await v.check(NUM, "000001")).toBe(false);
  });

  it("treats 404 (expired, used or never sent) and too many guesses as a rejected code", async () => {
    for (const code of [404, 429, 400]) {
      const { fetchFn } = stub(() => Response.json({ code: 20404 }, { status: code }));
      expect(await twilioVerifier(SID, TOKEN, SERVICE, fetchFn).check(NUM, "123456"), String(code)).toBe(false);
    }
  });

  it("throws unavailable for bad credentials, outages and network errors", async () => {
    for (const status of [401, 403, 500, 503]) {
      const { fetchFn } = stub(() => Response.json({}, { status }));
      const v = twilioVerifier(SID, TOKEN, SERVICE, fetchFn);
      await expect(v.check(NUM, "123456")).rejects.toBeInstanceOf(VerifierUnavailable);
      await expect(v.start(NUM)).rejects.toBeInstanceOf(VerifierUnavailable);
    }
    const { fetchFn } = stub(() => {
      throw new TypeError("network");
    });
    const v = twilioVerifier(SID, TOKEN, SERVICE, fetchFn);
    await expect(v.start(NUM)).rejects.toBeInstanceOf(VerifierUnavailable);
    await expect(v.check(NUM, "123456")).rejects.toBeInstanceOf(VerifierUnavailable);
  });

  it("maps a refused number to bad-number and Twilio's own limit to limited", async () => {
    await expect(
      twilioVerifier(SID, TOKEN, SERVICE, stub(() => Response.json({ code: 60200 }, { status: 400 })).fetchFn).start(
        NUM,
      ),
    ).rejects.toBeInstanceOf(VerifierBadNumber);
    await expect(
      twilioVerifier(SID, TOKEN, SERVICE, stub(() => Response.json({ code: 60203 }, { status: 429 })).fetchFn).start(
        NUM,
      ),
    ).rejects.toBeInstanceOf(VerifierLimited);
  });
});

describe("choosing a verifier", () => {
  it("prefers Twilio, falls back to the dev code, else none", async () => {
    const { seen, fetchFn } = stub(() => Response.json({ status: "pending" }));
    const twilio = verifierFor(
      {
        TWILIO_ACCOUNT_SID: SID,
        TWILIO_AUTH_TOKEN: TOKEN,
        TWILIO_VERIFY_SERVICE_SID: SERVICE,
        VERIFY_DEV_CODE: "000000",
      },
      fetchFn,
    );
    expect(await twilio?.check(NUM, "000000")).toBe(false);
    expect(seen).toHaveLength(1);

    const dev = verifierFor({ VERIFY_DEV_CODE: "000000", TWILIO_ACCOUNT_SID: SID }, fetchFn);
    expect(await dev?.check(NUM, "000000")).toBe(true);
    expect(await dev?.check(NUM, "000001")).toBe(false);
    expect(seen).toHaveLength(1);

    expect(verifierFor({})).toBeNull();
    expect(verifierFor({ VERIFY_DEV_CODE: "" })).toBeNull();
  });

  it("dev verifier sends nothing", async () => {
    await expect(devVerifier("000000").start(NUM)).resolves.toBeUndefined();
  });
});
