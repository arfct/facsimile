// Proving a number: the Worker makes a six-digit code (src/codes.ts), keeps
// only its hash, and texts it through Twilio Messaging from our verified
// toll-free number. The claim brings the code back and the Worker checks it
// itself. Twilio bills the text only: $0.0083 plus the carrier's fee in the
// US. Nothing here logs a number or a code.

import { codeKey, dropCode, putCode, takeCode } from "./codes";

// Requests for a code an hour, per number and per client address. They live
// here, not in index.ts: the Worker's main module may export only handlers.
export const CODES_PER_NUMBER = 3;
export const CODES_PER_ADDRESS = 10;

export interface Verifier {
  /** Texts a code to `number`. */
  start(number: string): Promise<void>;
  /** True, once, when `code` is the code last texted to `number` and still good. */
  check(number: string, code: string): Promise<boolean>;
}

/** Twilio failed or refused us (bad credentials, our sender, an outage). */
export class VerifierUnavailable extends Error {
  constructor(readonly status: number) {
    super(`verifier ${status}`);
  }
}

/** Twilio refused to text the number (not one it can reach, or opted out). */
export class VerifierBadNumber extends Error {}

/** Twilio's own request limit was reached. */
export class VerifierLimited extends Error {}

export interface VerifyEnv {
  TWILIO_ACCOUNT_SID?: string;
  TWILIO_AUTH_TOKEN?: string;
  TWILIO_FROM?: string;
  VERIFY_DEV_CODE?: string;
}

/** The text: one GSM-7 segment. The last line lets iOS and browsers offer the code for facsimile.fyi. */
export function codeText(code: string): string {
  return `FACSIMILE CODE ${code}. IT WORKS ONCE, FOR 10 MINUTES.\n\n@facsimile.fyi #${code}`;
}

// 400s that are about our account or sender, not the number: a From we do
// not own or that cannot send SMS, and a bad Messaging service.
// https://www.twilio.com/docs/api/errors
const OUR_FAULT = new Set([21212, 21606, 21659, 21701, 21703]);

/**
 * Codes made here and texted by Twilio Messaging over its REST API, with
 * HTTP Basic auth.
 * https://www.twilio.com/docs/messaging/api/message-resource#create-a-message-resource
 */
export function twilioVerifier(
  db: D1Database,
  accountSid: string,
  authToken: string,
  from: string,
  fetchFn: typeof fetch = (...a) => fetch(...a),
): Verifier {
  const url = `https://api.twilio.com/2010-04-01/Accounts/${encodeURIComponent(accountSid)}/Messages.json`;
  const auth = `Basic ${btoa(`${accountSid}:${authToken}`)}`;

  return {
    async start(number) {
      const key = await codeKey("number", number);
      const code = await putCode(db, key);
      let r: Response;
      try {
        r = await fetchFn(url, {
          method: "POST",
          headers: { authorization: auth, "content-type": "application/x-www-form-urlencoded" },
          body: new URLSearchParams({ To: number, From: from, Body: codeText(code) }).toString(),
        });
      } catch {
        await dropCode(db, key);
        throw new VerifierUnavailable(0);
      }
      if (r.ok) return;
      await dropCode(db, key);
      if (r.status === 429) throw new VerifierLimited();
      if (r.status === 400) {
        const b = (await r.json().catch(() => null)) as { code?: unknown } | null;
        if (typeof b?.code === "number" && OUR_FAULT.has(b.code)) throw new VerifierUnavailable(400);
        // 21211 not a valid number, 21614 not a mobile, 21408 a country we
        // have not allowed, 21610 the number texted STOP, and kin.
        throw new VerifierBadNumber();
      }
      throw new VerifierUnavailable(r.status);
    },

    async check(number, code) {
      return takeCode(db, await codeKey("number", number), code);
    },
  };
}

/** Local development and tests: nothing is texted and `code` is accepted. */
export function devVerifier(code: string): Verifier {
  return {
    async start() {},
    async check(_number, given) {
      return given === code;
    },
  };
}

const hasTwilio = (env: VerifyEnv) => Boolean(env.TWILIO_ACCOUNT_SID && env.TWILIO_AUTH_TOKEN && env.TWILIO_FROM);

/**
 * Whether numbers can be claimed at all. ENABLE_PHONE is a var in
 * wrangler.jsonc, "false" until the toll-free number passes Twilio's
 * verification; anything but "true" is off. Email addresses are not affected.
 */
export const phoneEnabled = (env: { ENABLE_PHONE?: string }) => env.ENABLE_PHONE === "true";

/**
 * The dev code when VERIFY_DEV_CODE is set and the Twilio secrets are not:
 * then no text or mail is sent, and this code proves any number or address.
 * A Worker with the Twilio secrets never takes it.
 */
export function devCode(env: VerifyEnv): string | null {
  if (hasTwilio(env)) return null;
  return env.VERIFY_DEV_CODE || null;
}

/**
 * Twilio when its three secrets are set, whatever VERIFY_DEV_CODE says; the
 * dev code otherwise; null when there is neither, and nobody can claim.
 */
export function verifierFor(env: VerifyEnv & { DB: D1Database }, fetchFn?: typeof fetch): Verifier | null {
  if (hasTwilio(env)) {
    return twilioVerifier(
      env.DB,
      env.TWILIO_ACCOUNT_SID as string,
      env.TWILIO_AUTH_TOKEN as string,
      env.TWILIO_FROM as string,
      fetchFn,
    );
  }
  if (env.VERIFY_DEV_CODE) return devVerifier(env.VERIFY_DEV_CODE);
  return null;
}
