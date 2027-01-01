// Proving a number: the Worker makes a six-digit code, keeps only a keyed hash
// of it (src/phone-codes.ts) and texts it through the adapter SMS_DELIVERY
// names (src/delivery.ts). The claim brings the code back and the Worker checks
// it itself. Nothing here logs a number or a code.

import {
  type Delivery,
  DeliveryUncertain,
  messagingDelivery,
  SMS_DELIVERIES,
  type SmsDelivery,
  UNKNOWN_REF,
  VerifierLimited,
  verifyDelivery,
} from "./delivery";
import { PhoneCodes } from "./phone-codes";
import { telnyxDelivery } from "./telnyx";

// Requests for a code. They live here, not in index.ts: the Worker's main
// module may export only handlers. The first two cover email addresses too.
export const CODES_PER_NUMBER = 3; // an hour
export const CODES_PER_ADDRESS = 10; // an hour, per client address
export const CODES_PER_SESSION = 5; // an hour, per run of the app
export const CODES_PER_NUMBER_DAY = 6;
export const CODES_PER_RANGE = 10; // an hour, per 10,000 numbers that differ in the last four digits
export const TEXTS_PER_DAY = 200; // in all, unless the var TEXTS_PER_DAY says otherwise

export const MIN_KEY_LENGTH = 32;

/** `repeat`: a live code went out moments ago, so nothing was sent. */
export type StartResult = "sent" | "uncertain" | "repeat";

export interface Verifier {
  /** True when `start` would send nothing because a code has just gone out. */
  isRecent(number: string): Promise<boolean>;
  /** Texts a code to `number`. */
  start(number: string): Promise<StartResult>;
  /** True, once, when `code` is the code last texted to `number` and still good. */
  check(number: string, code: string): Promise<boolean>;
  /** After a good check: tells the provider, whose routing uses it. Never throws. */
  settle(number: string): Promise<void>;
}

export interface VerifyEnv {
  SMS_DELIVERY?: string;
  CODE_KEY?: string;
  TWILIO_ACCOUNT_SID?: string;
  TWILIO_AUTH_TOKEN?: string;
  TWILIO_VERIFY_SERVICE_SID?: string;
  TWILIO_FROM?: string;
  TELNYX_API_KEY?: string;
  TELNYX_VERIFY_PROFILE_ID?: string;
  VERIFY_DEV_CODE?: string;
}

export function smsVerifier(codes: PhoneCodes, delivery: Delivery): Verifier {
  const close = async (number: string, key: string, outcome: "approved" | "canceled") => {
    if (!delivery.close) return;
    const ref = await codes.openRef(key);
    if (ref === null) return;
    await delivery.close(number, ref, outcome);
    await codes.clearRef(key, ref);
  };

  return {
    async isRecent(number) {
      return codes.isRecent(await codes.keyFor(number));
    },

    async start(number) {
      const key = await codes.keyFor(number);
      if (await codes.isRecent(key)) return "repeat";
      // Before the old code is replaced: if this fails nothing is sent and the
      // old code still works.
      await close(number, key, "canceled");
      const code = await codes.issue(key);
      if (code === null) return "repeat";
      let ref: string | null;
      try {
        ref = await delivery.send(number, code);
      } catch (e) {
        // The text may be on its way, so the code stays good.
        if (e instanceof DeliveryUncertain) return "uncertain";
        // At its limit Verify may still hold a verification open.
        await codes.revoke(key, code, e instanceof VerifierLimited ? UNKNOWN_REF : null);
        throw e;
      }
      await codes.setRef(key, code, ref);
      return "sent";
    },

    async check(number, code) {
      return codes.take(await codes.keyFor(number), code);
    },

    async settle(number) {
      // When this fails the ref stays, and the next start cancels it.
      await close(number, await codes.keyFor(number), "approved").catch(() => {});
    },
  };
}

/** Local development and tests: nothing is texted and `code` is accepted. */
export function devVerifier(code: string): Verifier {
  return {
    async isRecent() {
      return false;
    },
    async start() {
      return "sent";
    },
    async check(_number, given) {
      return given === code;
    },
    async settle() {},
  };
}

// What each way of texting needs, besides CODE_KEY.
const SETTINGS = {
  "twilio-verify": ["TWILIO_ACCOUNT_SID", "TWILIO_AUTH_TOKEN", "TWILIO_VERIFY_SERVICE_SID"],
  "twilio-messaging": ["TWILIO_ACCOUNT_SID", "TWILIO_AUTH_TOKEN", "TWILIO_FROM"],
  "telnyx-verify": ["TELNYX_API_KEY", "TELNYX_VERIFY_PROFILE_ID"],
} as const satisfies Record<SmsDelivery, readonly (keyof VerifyEnv)[]>;

const hasProvider = (env: VerifyEnv) => SMS_DELIVERIES.some((d) => SETTINGS[d].every((name) => env[name]));

/** SMS_DELIVERY when it is one of ours, else null. */
export const smsDelivery = (env: VerifyEnv): SmsDelivery | null =>
  SMS_DELIVERIES.find((d) => d === env.SMS_DELIVERY) ?? null;

/**
 * Whether numbers can be claimed at all. ENABLE_PHONE is a var in
 * wrangler.jsonc; anything but "true" is off. Email addresses are not affected.
 */
export const phoneEnabled = (env: { ENABLE_PHONE?: string }) => env.ENABLE_PHONE === "true";

/**
 * The dev code when VERIFY_DEV_CODE is set and no provider's secrets are: then
 * no text or mail is sent, and this code proves any number or address. A Worker
 * with Twilio's or Telnyx's secrets never takes it, whatever SMS_DELIVERY says.
 */
export function devCode(env: VerifyEnv): string | null {
  if (hasProvider(env)) return null;
  return env.VERIFY_DEV_CODE || null;
}

/** The most texts in a day, over everyone: the var TEXTS_PER_DAY, where "0" stops them. */
export function textsPerDay(env: { TEXTS_PER_DAY?: string }): number {
  return /^[0-9]+$/.test(env.TEXTS_PER_DAY ?? "") ? Number(env.TEXTS_PER_DAY) : TEXTS_PER_DAY;
}

/** The names of the settings that texting a code still needs: never their values. */
export function missingSettings(env: VerifyEnv): string[] {
  const delivery = smsDelivery(env);
  const missing: string[] = delivery ? SETTINGS[delivery].filter((name) => !env[name]) : ["SMS_DELIVERY"];
  if ((env.CODE_KEY ?? "").length < MIN_KEY_LENGTH) missing.unshift("CODE_KEY");
  return missing;
}

/** The adapter for `name`. There is no falling back to another: that could text twice. */
function deliveryFor(name: SmsDelivery, env: VerifyEnv, fetchFn?: typeof fetch): Delivery {
  const value = (setting: keyof VerifyEnv) => env[setting] as string;
  if (name === "telnyx-verify") {
    return telnyxDelivery({ apiKey: value("TELNYX_API_KEY"), profileId: value("TELNYX_VERIFY_PROFILE_ID"), fetchFn });
  }
  const account = { accountSid: value("TWILIO_ACCOUNT_SID"), authToken: value("TWILIO_AUTH_TOKEN"), fetchFn };
  return name === "twilio-messaging"
    ? messagingDelivery({ ...account, from: value("TWILIO_FROM") })
    : verifyDelivery({ ...account, serviceSid: value("TWILIO_VERIFY_SERVICE_SID") });
}

/** The dev code's verifier, or the one SMS_DELIVERY names; null when a setting is missing, and nobody can claim. */
export function verifierFor(env: VerifyEnv & { DB: D1Database }, fetchFn?: typeof fetch): Verifier | null {
  const dev = devCode(env);
  if (dev) return devVerifier(dev);
  const delivery = smsDelivery(env);
  if (!delivery || missingSettings(env).length) return null;
  return smsVerifier(new PhoneCodes(env.DB, env.CODE_KEY as string), deliveryFor(delivery, env, fetchFn));
}
