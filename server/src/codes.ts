// Codes the Worker makes itself, for numbers (sent by Twilio Messaging) and
// email addresses (sent by Cloudflare Email Sending). Six digits from
// crypto.getRandomValues; D1 keeps only hashes, in the table email_codes
// (migration 0003, named before numbers used it). A code is good for 10
// minutes, once, and dies after 5 wrong guesses. A new code for a key
// replaces the old one. Nothing here logs a key's source or a code.

export const CODE_TTL_MS = 10 * 60 * 1000;
export const MAX_WRONG = 5;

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

/** The row key for an address or number: a hash, never the value. */
export const codeKey = (kind: "email" | "number", value: string) => sha256(`${kind}:${value}`);
const codeHash = (key: string, code: string) => sha256(`${key}:${code}`);

/** Makes a code for `key`, keeps its hash and returns the code. */
export async function putCode(db: D1Database, key: string, now = Date.now()): Promise<string> {
  const code = newCode();
  await db.batch([
    db.prepare("DELETE FROM email_codes WHERE expires <= ?").bind(now),
    db
      .prepare(
        "INSERT INTO email_codes (key, code_hash, expires, wrong) VALUES (?, ?, ?, 0) ON CONFLICT (key) DO UPDATE SET code_hash = excluded.code_hash, expires = excluded.expires, wrong = 0",
      )
      .bind(key, await codeHash(key, code), now + CODE_TTL_MS),
  ]);
  return code;
}

/** Removes the code for `key`: used when sending it failed. */
export async function dropCode(db: D1Database, key: string): Promise<void> {
  await db.prepare("DELETE FROM email_codes WHERE key = ?").bind(key).run();
}

/**
 * True, once, when `code` is the live code for `key`. A wrong guess counts
 * against the code; the fifth kills it.
 */
export async function takeCode(db: D1Database, key: string, code: string, now = Date.now()): Promise<boolean> {
  const used = await db
    .prepare("DELETE FROM email_codes WHERE key = ? AND code_hash = ? AND expires > ? AND wrong < ? RETURNING key")
    .bind(key, await codeHash(key, code), now, MAX_WRONG)
    .first();
  if (used) return true;
  const row = await db
    .prepare("UPDATE email_codes SET wrong = wrong + 1 WHERE key = ? RETURNING wrong, expires")
    .bind(key)
    .first<{ wrong: number; expires: number }>();
  if (row && (row.wrong >= MAX_WRONG || row.expires <= now)) await dropCode(db, key);
  return false;
}
