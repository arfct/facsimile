// The codes for numbers, in D1 (migration 0015). Everything that decides
// whether a code is good is here and none of it depends on how the text was
// sent, so a code outlives a change of SMS_DELIVERY. Each change of state is
// one statement or one batch (a transaction), so requests that race cannot
// send twice, use a code twice or guess more than MAX_WRONG times.

import { CODE_TTL_MS, MAX_WRONG, newCode } from "./codes";
import { UNKNOWN_REF } from "./delivery";

/** Another code for a number is not sent until this long after the last. */
export const RESEND_MS = 30 * 1000;

const EXPIRED_KEPT_MS = 60 * 1000;

export async function hmac(secret: string, value: string): Promise<string> {
  const bytes = new TextEncoder();
  const key = await crypto.subtle.importKey("raw", bytes.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, [
    "sign",
  ]);
  const mac = await crypto.subtle.sign("HMAC", key, bytes.encode(value));
  return [...new Uint8Array(mac)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export class PhoneCodes {
  constructor(
    private readonly db: D1Database,
    private readonly secret: string,
  ) {}

  keyFor(number: string): Promise<string> {
    return hmac(this.secret, `phone:${number}`);
  }

  private hash(key: string, code: string): Promise<string> {
    return hmac(this.secret, `code:${key}:${code}`);
  }

  /** True while a live code was sent too recently to send another. */
  async isRecent(key: string, now = Date.now()): Promise<boolean> {
    const row = await this.db
      .prepare("SELECT 1 FROM phone_codes WHERE key = ? AND code_hash IS NOT NULL AND sent > ?")
      .bind(key, now - RESEND_MS)
      .first();
    return row !== null;
  }

  async openRef(key: string): Promise<string | null> {
    const row = await this.db
      .prepare("SELECT provider_ref FROM phone_codes WHERE key = ?")
      .bind(key)
      .first<{ provider_ref: string | null }>();
    return row?.provider_ref ?? null;
  }

  /**
   * Makes a code, replacing any earlier one, and returns it to be sent; null
   * when a live code was sent within RESEND_MS, so of two requests at once
   * only one sends. The ref starts unknown, in case the Worker stops mid-send.
   */
  async issue(key: string, now = Date.now()): Promise<string | null> {
    const code = newCode();
    const [, issued] = await this.db.batch([
      this.db.prepare("DELETE FROM phone_codes WHERE expires <= ?").bind(now - EXPIRED_KEPT_MS),
      this.db
        .prepare(
          `INSERT INTO phone_codes (key, code_hash, expires, wrong, sent, provider_ref) VALUES (?, ?, ?, 0, ?, ?)
           ON CONFLICT (key) DO UPDATE SET code_hash = excluded.code_hash, expires = excluded.expires, wrong = 0,
             sent = excluded.sent, provider_ref = excluded.provider_ref
           WHERE phone_codes.code_hash IS NULL OR phone_codes.sent <= ?
           RETURNING key`,
        )
        .bind(key, await this.hash(key, code), now + CODE_TTL_MS, now, UNKNOWN_REF, now - RESEND_MS),
    ]);
    return issued?.results.length ? code : null;
  }

  /** Records what the provider opened for `code`, or null for nothing. */
  async setRef(key: string, code: string, ref: string | null): Promise<void> {
    await this.db
      .prepare("UPDATE phone_codes SET provider_ref = ? WHERE key = ? AND code_hash = ?")
      .bind(ref, key, await this.hash(key, code))
      .run();
  }

  /** Forgets `ref` once the provider has been told how it ended. */
  async clearRef(key: string, ref: string): Promise<void> {
    await this.db
      .prepare("UPDATE phone_codes SET provider_ref = NULL WHERE key = ? AND provider_ref = ? AND code_hash IS NULL")
      .bind(key, ref)
      .run();
  }

  /** Kills `code` when it was certainly not sent, so another can be asked for at once. */
  async revoke(key: string, code: string, ref: string | null): Promise<void> {
    await this.db
      .prepare("UPDATE phone_codes SET code_hash = NULL, provider_ref = ? WHERE key = ? AND code_hash = ?")
      .bind(ref, key, await this.hash(key, code))
      .run();
  }

  /**
   * True, once, when `code` is the live code. Otherwise the guess counts, and
   * the MAX_WRONGth kills the code. One batch: guesses made in parallel are
   * each counted before the next is compared.
   */
  async take(key: string, code: string, now = Date.now()): Promise<boolean> {
    const [used] = await this.db.batch([
      this.db
        .prepare(
          "UPDATE phone_codes SET code_hash = NULL WHERE key = ? AND code_hash = ? AND expires > ? AND wrong < ? RETURNING key",
        )
        .bind(key, await this.hash(key, code), now, MAX_WRONG),
      this.db
        .prepare(
          `UPDATE phone_codes SET wrong = wrong + 1, code_hash = CASE WHEN wrong + 1 >= ? THEN NULL ELSE code_hash END
           WHERE key = ? AND code_hash IS NOT NULL`,
        )
        .bind(MAX_WRONG, key),
    ]);
    return Boolean(used?.results.length);
  }
}
