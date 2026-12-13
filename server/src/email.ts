// Email addresses as machines (a hidden feature: docs/plans, "Email
// addresses"). An address works wherever a number does. Its code is made
// by the Worker (src/codes.ts), as a number's is, and sent by Cloudflare
// Email Sending, with only a hash of it kept in D1. A code is good
// for 10 minutes, once, and dies after 5 wrong guesses. Nothing here logs an
// address or a code.

import { CODE_TTL_MS, codeKey, dropCode, MAX_WRONG, newCode, putCode, takeCode } from "./codes";

export { CODE_TTL_MS, MAX_WRONG, newCode };
export const DEFAULT_FROM = "hello@facsimile.fyi";

// Simple on purpose: one @, a dotted domain of letters, digits and hyphens,
// and the usual characters before the @. Lower-cased first.
const EMAIL =
  /^[a-z0-9.!#$%&'*+/=?^_`{|}~-]{1,64}@[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$/;

export const isEmail = (v: string) => v.includes("@");

/** The address lower-cased, or null when it is not one. */
export function cleanEmail(v: string): string | null {
  const s = v.trim().toLowerCase();
  if (s.length > 254 || !EMAIL.test(s)) return null;
  return s;
}

/** "margot@example.com" -> "m***@example.com". */
export function maskEmail(address: string): string {
  const at = address.lastIndexOf("@");
  if (at < 1) return address;
  return `${address.slice(0, 1)}***${address.slice(at)}`;
}

/** The key of an address in email_codes: a hash, never the address. */
export const addressKey = (address: string) => codeKey("email", address);

/** The mail: plain text, short, in the product's words. */
export function codeMail(code: string): { subject: string; text: string } {
  return {
    subject: `FACSIMILE CODE ${code}`,
    text: [
      `YOUR CODE IS ${code}.`,
      "",
      "TYPE IT UNDER CODE TO CLAIM THIS ADDRESS AS A MACHINE.",
      "IT WORKS ONCE, FOR 10 MINUTES.",
      "",
      "IF YOU DID NOT ASK FOR IT, IGNORE THIS MAIL.",
      "",
      "FACSIMILE.FYI",
      "",
    ].join("\n"),
  };
}

export class MailUnavailable extends Error {}

/**
 * Makes a code for `address`, keeps its hash (replacing any earlier code for
 * the address) and mails it. Throws MailUnavailable without the binding or
 * when the send fails; the stored code is removed then.
 */
export async function startEmail(
  db: D1Database,
  mail: SendEmail | undefined,
  from: string | undefined,
  address: string,
  now = Date.now(),
): Promise<void> {
  if (!mail) throw new MailUnavailable();
  const key = await addressKey(address);
  const code = await putCode(db, key, now);
  try {
    await mail.send({ to: address, from: { email: from || DEFAULT_FROM, name: "FACSIMILE" }, ...codeMail(code) });
  } catch {
    await dropCode(db, key);
    throw new MailUnavailable();
  }
}

/**
 * True, once, when `code` is the live code for `address`. A wrong guess
 * counts against the code; the fifth kills it.
 */
export async function checkEmail(db: D1Database, address: string, code: string, now = Date.now()): Promise<boolean> {
  return takeCode(db, await addressKey(address), code, now);
}
