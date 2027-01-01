// Getting a code we made to a phone. An adapter only carries the code: it
// never decides whether one is good (src/phone-codes.ts does). Twilio's two are
// here: Twilio Verify with a custom code, and Programmable Messaging. Telnyx's
// is in telnyx.ts. None of the APIs documents an idempotency key, so nothing
// sends again. Nothing here logs, and no error carries a number or a code.

/** The values of SMS_DELIVERY. */
export const SMS_DELIVERIES = ["twilio-verify", "twilio-messaging", "telnyx-verify"] as const;
export type SmsDelivery = (typeof SMS_DELIVERIES)[number];

export interface Delivery {
  /** Texts `code`. Returns the ID of what the provider holds open until `close`, or null for nothing. */
  send(number: string, code: string): Promise<string | null>;
  /** Tells the provider how `ref` ended; UNKNOWN_REF is whatever is open for `number`. */
  close?(number: string, ref: string, outcome: "approved" | "canceled"): Promise<void>;
}

/** Something may be open at the provider, but its ID was never learned. */
export const UNKNOWN_REF = "?";

/** The provider refused us or failed for certain: nothing was sent. */
export class VerifierUnavailable extends Error {
  constructor(
    readonly status: number,
    readonly providerCode: number | string | null = null,
  ) {
    super(`verifier ${status}`);
  }
}

/** The provider will not text the number (not one it can reach, or opted out). */
export class VerifierBadNumber extends Error {}

/** The provider does not text that country for us. */
export class VerifierBadDestination extends Error {}

/** One of the provider's own request limits was reached. */
export class VerifierLimited extends Error {}

/** No answer, or a 5xx: the text may have been sent, so it must not be sent again. */
export class DeliveryUncertain extends Error {
  constructor(readonly status: number) {
    super(`delivery uncertain ${status}`);
  }
}

const TIMEOUT_MS = 10 * 1000;

// https://www.twilio.com/docs/api/errors
const LIMITED = new Set([20429, 60203, 60212]);
// A landline, which is refused with a 403 and not a 400.
const BAD_NUMBER = new Set([60205]);
// A country the account's geo permissions, or Verify's, do not allow.
const BAD_DESTINATION = new Set([21408, 60605]);
// 400s that are about our account or sender, not the number: a From we do not
// own or that cannot send SMS, a bad Messaging service, a trial account's
// unverified recipient, and traffic blocked by Fraud Guard or account review.
const OUR_FAULT = new Set([21212, 21606, 21608, 21659, 21701, 21703, 60238, 60410]);

interface TwilioOptions {
  accountSid: string;
  authToken: string;
  fetchFn?: typeof fetch;
}

export type Body = Record<string, unknown> | null;

/** One POST, never repeated. Throws DeliveryUncertain when it cannot tell whether it was acted on. */
export async function postOnce(
  url: string,
  headers: Record<string, string>,
  body: string,
  fetchFn: typeof fetch = (...a) => fetch(...a),
): Promise<{ status: number; ok: boolean; body: Body }> {
  let r: Response;
  try {
    r = await fetchFn(url, {
      method: "POST",
      headers,
      body,
      redirect: "manual",
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
  } catch {
    throw new DeliveryUncertain(0);
  }
  if (r.status >= 500 || r.status === 408) throw new DeliveryUncertain(r.status);
  return { status: r.status, ok: r.ok, body: (await r.json().catch(() => null)) as Body };
}

const post = ({ accountSid, authToken, fetchFn }: TwilioOptions, url: string, form: Record<string, string>) =>
  postOnce(
    url,
    {
      authorization: `Basic ${btoa(`${accountSid}:${authToken}`)}`,
      "content-type": "application/x-www-form-urlencoded",
    },
    new URLSearchParams(form).toString(),
    fetchFn,
  );

function refusal(status: number, body: Body): Error {
  const code = typeof body?.code === "number" ? body.code : null;
  if (status === 429 || (code !== null && LIMITED.has(code))) return new VerifierLimited();
  if (code !== null && BAD_NUMBER.has(code)) return new VerifierBadNumber();
  if (code !== null && BAD_DESTINATION.has(code)) return new VerifierBadDestination();
  // 21211 not a valid number, 21614 not a mobile, 21610 the number texted STOP,
  // 60200 a bad To, and kin.
  if (status === 400 && !(code !== null && OUR_FAULT.has(code))) return new VerifierBadNumber();
  return new VerifierUnavailable(status, code);
}

/**
 * Twilio Verify, carrying our code as CustomCode. Verify's own check is never
 * called. Its verification stays open for 10 minutes, and a different code for
 * the same number needs the open one canceled first.
 * https://www.twilio.com/docs/verify/api/customization-options
 * https://www.twilio.com/docs/verify/api/verification#update-a-verification-status
 */
export function verifyDelivery(options: TwilioOptions & { serviceSid: string }): Delivery {
  const url = `https://verify.twilio.com/v2/Services/${encodeURIComponent(options.serviceSid)}/Verifications`;
  return {
    async send(number, code) {
      const r = await post(options, url, { To: number, Channel: "sms", CustomCode: code });
      if (!r.ok) throw refusal(r.status, r.body);
      return typeof r.body?.sid === "string" ? r.body.sid : UNKNOWN_REF;
    },
    async close(number, ref, outcome) {
      const target = encodeURIComponent(ref === UNKNOWN_REF ? number : ref);
      const r = await post(options, `${url}/${target}`, { Status: outcome }).catch((e) => {
        throw e instanceof DeliveryUncertain ? new VerifierUnavailable(e.status) : e;
      });
      // 404: it expired or was closed already.
      if (!r.ok && r.status !== 404) throw new VerifierUnavailable(r.status);
    },
  };
}

/** The text: one GSM-7 segment. The last line lets iOS and browsers offer the code for facsimile.fyi. */
export function codeText(code: string): string {
  return `FACSIMILE CODE ${code}. IT WORKS ONCE, FOR 10 MINUTES.\n\n@facsimile.fyi #${code}`;
}

/**
 * Twilio Programmable Messaging, from our own number. Only for a toll-free
 * sender Twilio has approved for codes: before that, Twilio accepts the
 * message and the carrier drops it.
 * https://www.twilio.com/docs/messaging/api/message-resource#create-a-message-resource
 */
export function messagingDelivery(options: TwilioOptions & { from: string }): Delivery {
  const url = `https://api.twilio.com/2010-04-01/Accounts/${encodeURIComponent(options.accountSid)}/Messages.json`;
  return {
    async send(number, code) {
      const r = await post(options, url, { To: number, From: options.from, Body: codeText(code) });
      if (!r.ok) throw refusal(r.status, r.body);
      return null;
    },
  };
}
