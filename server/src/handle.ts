// Handles: 10 characters of Crockford base32 that stand for a claimed
// address, so a link to a person never carries the number. 50 bits from
// crypto.getRandomValues. See "The format" in docs/plans/2026-12-12-deep-links.md.
import type { Env } from "./store";

const ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
export const HANDLE_LENGTH = 10;
const CANONICAL = /^[0-9A-HJKMNP-TV-Z]{10}$/;

export function newHandle(): string {
  // 256 is a multiple of 32, so each byte's low five bits are uniform.
  const b = crypto.getRandomValues(new Uint8Array(HANDLE_LENGTH));
  return [...b].map((x) => ALPHABET[x & 31]).join("");
}

// A handle as read from a link or a `to` entry: case-insensitive, with I and
// L read as 1 and O as 0, as Crockford prescribes. Null when it is not one.
export function readHandle(v: string): string | null {
  const s = v.toUpperCase().replace(/[IL]/g, "1").replace(/O/g, "0");
  return CANONICAL.test(s) ? s : null;
}

// The address's handle, made when it has none. The address must be in
// `numbers` already.
export async function ensureHandle(env: Env, number: string): Promise<string> {
  const find = env.DB.prepare("SELECT handle FROM handles WHERE number = ?").bind(number);
  const found = await find.first<{ handle: string }>();
  if (found) return found.handle;
  for (let i = 0; i < 4; i++) {
    // ON CONFLICT covers both a second claim racing this one (number) and a
    // collision with another address's handle (handle); the read decides.
    await env.DB.prepare("INSERT INTO handles (handle, number, created) VALUES (?, ?, ?) ON CONFLICT DO NOTHING")
      .bind(newHandle(), number, Date.now())
      .run();
    const made = await find.first<{ handle: string }>();
    if (made) return made.handle;
  }
  throw new Error("handle-collision");
}

// The address a handle stands for, or null for an unknown handle.
export async function resolveHandle(env: Env, handle: string): Promise<string | null> {
  const row = await env.DB.prepare("SELECT number FROM handles WHERE handle = ?")
    .bind(handle)
    .first<{ number: string }>();
  return row?.number ?? null;
}
