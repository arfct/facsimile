// Proving a number: a code is texted to it and the claim brings the code back.
// The provider holds the code; the Worker never stores one, never logs one,
// and never logs the number it was sent to.

// Requests for a code an hour, per number and per client address. They live
// here, not in index.ts: the Worker's main module may export only handlers.
export const CODES_PER_NUMBER = 3;
export const CODES_PER_ADDRESS = 10;

export interface Verifier {
  /** Texts a code to `number`. */
  start(number: string): Promise<void>;
  /** True when `code` is the code last texted to `number` and still good. */
  check(number: string, code: string): Promise<boolean>;
}

/** The provider failed or refused us (bad credentials, outage). */
export class VerifierUnavailable extends Error {
  constructor(readonly status: number) {
    super(`verifier ${status}`);
  }
}

/** The provider refused to text the number (it is not a number it can reach). */
export class VerifierBadNumber extends Error {}

/** The provider's own sending limit for the number was reached. */
export class VerifierLimited extends Error {}

export interface VerifyEnv {
  TWILIO_ACCOUNT_SID?: string;
  TWILIO_AUTH_TOKEN?: string;
  TWILIO_VERIFY_SERVICE_SID?: string;
  VERIFY_DEV_CODE?: string;
}

/**
 * Twilio Verify v2 over its REST API, with HTTP Basic auth.
 * https://www.twilio.com/docs/verify/api/verification
 * https://www.twilio.com/docs/verify/api/verification-check
 */
export function twilioVerifier(
  accountSid: string,
  authToken: string,
  serviceSid: string,
  fetchFn: typeof fetch = (...a) => fetch(...a),
): Verifier {
  const base = `https://verify.twilio.com/v2/Services/${encodeURIComponent(serviceSid)}`;
  const auth = `Basic ${btoa(`${accountSid}:${authToken}`)}`;
  const post = (path: string, form: Record<string, string>) =>
    fetchFn(`${base}/${path}`, {
      method: "POST",
      headers: { authorization: auth, "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams(form).toString(),
    });

  return {
    async start(number) {
      let r: Response;
      try {
        r = await post("Verifications", { To: number, Channel: "sms" });
      } catch {
        throw new VerifierUnavailable(0);
      }
      if (r.ok) return;
      if (r.status === 429) throw new VerifierLimited();
      // 400 is Twilio's answer to a number it cannot text (error 60200 and kin).
      if (r.status === 400) throw new VerifierBadNumber();
      throw new VerifierUnavailable(r.status);
    },

    async check(number, code) {
      let r: Response;
      try {
        r = await post("VerificationCheck", { To: number, Code: code });
      } catch {
        throw new VerifierUnavailable(0);
      }
      if (r.ok) {
        const b = (await r.json().catch(() => null)) as { status?: unknown } | null;
        return b?.status === "approved";
      }
      // Bad credentials or Twilio down: not the claimant's fault.
      if (r.status === 401 || r.status === 403 || r.status >= 500) throw new VerifierUnavailable(r.status);
      // 404: no pending verification (expired, used, or never sent). 429/400:
      // too many wrong guesses for this code. Each is a rejected code.
      return false;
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

/**
 * The dev code when VERIFY_DEV_CODE is set and the Twilio secrets are not:
 * then no text or mail is sent, and this code proves any number or address.
 * A Worker with the Twilio secrets never takes it.
 */
export function devCode(env: VerifyEnv): string | null {
  const { TWILIO_ACCOUNT_SID: sid, TWILIO_AUTH_TOKEN: token, TWILIO_VERIFY_SERVICE_SID: service } = env;
  if (sid && token && service) return null;
  return env.VERIFY_DEV_CODE || null;
}

/**
 * Twilio when its three secrets are set, whatever VERIFY_DEV_CODE says; the
 * dev code otherwise; null when there is neither, and nobody can claim.
 */
export function verifierFor(env: VerifyEnv, fetchFn?: typeof fetch): Verifier | null {
  const { TWILIO_ACCOUNT_SID: sid, TWILIO_AUTH_TOKEN: token, TWILIO_VERIFY_SERVICE_SID: service } = env;
  if (sid && token && service) return twilioVerifier(sid, token, service, fetchFn);
  if (env.VERIFY_DEV_CODE) return devVerifier(env.VERIFY_DEV_CODE);
  return null;
}
