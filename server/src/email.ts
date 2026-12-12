// Email addresses as stations (a hidden feature: docs/plans, "Email
// addresses"). An address works wherever a number does. Its code is made
// here, not by a provider: six digits from crypto.getRandomValues, sent by
// Cloudflare Email Sending, with only a hash of it kept in D1. A code is good
// for 10 minutes, once, and dies after 5 wrong guesses. Nothing here logs an
// address or a code.

export const CODE_TTL_MS = 10 * 60 * 1000;
export const MAX_WRONG = 5;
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

/** Six digits, uniform: rejection sampling over 32-bit values. */
export function newCode(): string {
  const limit = 4_294_000_000; // the largest multiple of 1e6 below 2^32
  const buf = new Uint32Array(1);
  for (;;) {
    crypto.getRandomValues(buf);
    const v = buf[0] as number;
    if (v < limit) return String(v % 1_000_000).padStart(6, "0");
  }
}

async function sha256(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** The key of an address in email_codes: a hash, never the address. */
export const addressKey = (address: string) => sha256(`email:${address}`);
const codeHash = (key: string, code: string) => sha256(`${key}:${code}`);

/** The mail: plain text, short, in the product's words. */
export function codeMail(code: string): { subject: string; text: string } {
  return {
    subject: `FACSIMILE CODE ${code}`,
    text: [
      `YOUR CODE IS ${code}.`,
      "",
      "TYPE IT UNDER CODE TO CLAIM THIS ADDRESS AS A STATION.",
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
  const code = newCode();
  await db.batch([
    db.prepare("DELETE FROM email_codes WHERE expires <= ?").bind(now),
    db
      .prepare(
        "INSERT INTO email_codes (key, code_hash, expires, wrong) VALUES (?, ?, ?, 0) ON CONFLICT (key) DO UPDATE SET code_hash = excluded.code_hash, expires = excluded.expires, wrong = 0",
      )
      .bind(key, await codeHash(key, code), now + CODE_TTL_MS),
  ]);
  try {
    await mail.send({ to: address, from: { email: from || DEFAULT_FROM, name: "FACSIMILE" }, ...codeMail(code) });
  } catch {
    await db.prepare("DELETE FROM email_codes WHERE key = ?").bind(key).run();
    throw new MailUnavailable();
  }
}

/**
 * True, once, when `code` is the live code for `address`. A wrong guess
 * counts against the code; the fifth kills it.
 */
export async function checkEmail(db: D1Database, address: string, code: string, now = Date.now()): Promise<boolean> {
  const key = await addressKey(address);
  const used = await db
    .prepare("DELETE FROM email_codes WHERE key = ? AND code_hash = ? AND expires > ? AND wrong < ? RETURNING key")
    .bind(key, await codeHash(key, code), now, MAX_WRONG)
    .first();
  if (used) return true;
  const row = await db
    .prepare("UPDATE email_codes SET wrong = wrong + 1 WHERE key = ? RETURNING wrong, expires")
    .bind(key)
    .first<{ wrong: number; expires: number }>();
  if (row && (row.wrong >= MAX_WRONG || row.expires <= now)) {
    await db.prepare("DELETE FROM email_codes WHERE key = ?").bind(key).run();
  }
  return false;
}
