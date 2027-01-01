// Telnyx Verify, carrying our code as custom_code. Telnyx's own check is never
// called, and its API has nothing to cancel or approve a verification with, so
// nothing is held open here: Telnyx lets each one expire.
// https://developers.telnyx.com/api-reference/verify/trigger-sms-verification

import { CODE_TTL_MS } from "./codes";
import {
  type Body,
  type Delivery,
  DeliveryUncertain,
  postOnce,
  VerifierBadDestination,
  VerifierBadNumber,
  VerifierLimited,
  VerifierUnavailable,
} from "./delivery";

const URL_SMS = "https://api.telnyx.com/v2/verifications/sms";

// Verify documents only a 400 with a list of errors, not which ones, so these
// are from the general list. Any other code is taken as a fault of ours.
// https://developers.telnyx.com/docs/development/api-fundamentals/api-errors
// Invalid, not E.164, a landline, refused by the carrier, or texted STOP.
const BAD_NUMBER = new Set(["10002", "10016", "40001", "40012", "40300", "40310"]);
// Not a country the profile allows, or not one that can be texted.
const BAD_DESTINATION = new Set(["40301", "40309", "40319"]);
const LIMITED = new Set(["10011", "40011", "40049"]);
// "Unexpected error" and "Request timeout": neither says nothing was sent.
const UNCERTAIN = new Set(["10007", "10008"]);

interface TelnyxError {
  code?: unknown;
  source?: { pointer?: unknown };
}

function refusal(status: number, body: Body): Error {
  const errors = (Array.isArray(body?.errors) ? body.errors : []) as (TelnyxError | null)[];
  // Digits only, so nothing else Telnyx might put there can reach the log.
  const codes = errors.map((e) => String(e?.code)).filter((c) => /^[0-9]{1,10}$/.test(c));
  const any = (set: Set<string>) => codes.some((c) => set.has(c));
  if (any(UNCERTAIN)) return new DeliveryUncertain(status);
  if (status === 429 || any(LIMITED)) return new VerifierLimited();
  if (any(BAD_DESTINATION)) return new VerifierBadDestination();
  if (any(BAD_NUMBER) || errors.some((e) => /\/phone_number$/.test(String(e?.source?.pointer)))) {
    return new VerifierBadNumber();
  }
  return new VerifierUnavailable(status, codes[0] ?? null);
}

export function telnyxDelivery(options: { apiKey: string; profileId: string; fetchFn?: typeof fetch }): Delivery {
  return {
    async send(number, code) {
      const r = await postOnce(
        URL_SMS,
        { authorization: `Bearer ${options.apiKey}`, "content-type": "application/json" },
        JSON.stringify({
          phone_number: number,
          verify_profile_id: options.profileId,
          custom_code: code,
          timeout_secs: CODE_TTL_MS / 1000,
        }),
        options.fetchFn,
      );
      if (!r.ok) throw refusal(r.status, r.body);
      if ((r.body?.data as { status?: unknown } | undefined)?.status === "error") throw new DeliveryUncertain(r.status);
      return null;
    },
  };
}
