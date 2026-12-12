// The review account, for Apple's Beta App Review and App Review and for
// Google Play's review: one email address, REVIEW_ADDRESS in wrangler.jsonc's
// vars, that signs in with no code and always shows the same faxes.
//
// - Asking for a code for it (POST /api/v1/verifications) sends no mail and
//   answers `200 { "codeRequired": false }`; the apps then claim at once,
//   with no code. A claim for it needs no code and accepts any code an older
//   build sends, so an older build signs in with whatever six digits are
//   typed. Claims are limited to REVIEW_CLAIMS_PER_ADDRESS an hour from one
//   client address (`429 too-many-requests`).
// - Each station claimed on it receives the sample faxes in src/sample-fax.ts,
//   in order, from the house station, and nothing held from earlier: every
//   reviewer's device starts with the same roll. The samples are ordinary
//   faxes, deleted from the server once printed like any other; the app keeps
//   what it printed on its roll, and a new sign-in gets a fresh set.
// - Nobody else can fax it (a recipient on the review address is `unclaimed`
//   to every other sender), and it can fax only itself: a fax from it goes to
//   the sending station alone, so reviewers on two devices do not see each
//   other's faxes, and an open sign-in cannot be used to fax real people.
import { cleanEmail } from "./email";
import { SAMPLE_FAXES, SAMPLE_FROM_NAME } from "./sample-fax";
import { type Env, htmlKey, log, photoKey } from "./store";

export const REVIEW_CLAIMS_PER_ADDRESS = 10;

// The house station: the sender of the sample faxes. Its address is not a
// number or an email address, so it can never be claimed, faxed or given a
// handle, and its token hash is not a SHA-256 digest, so no token matches it.
// It is printed as given (`mask` leaves addresses without `+` or `@` alone).
export const HOUSE_ID = "house";
export const HOUSE_NUMBER = "FACSIMILE.FYI";

/** The review address, lower-cased, or null when it is not configured. */
export function reviewAddress(env: Env): string | null {
  const v = env.REVIEW_ADDRESS?.trim();
  return v ? cleanEmail(v) : null;
}

export function isReview(env: Env, address: string): boolean {
  const r = reviewAddress(env);
  return r !== null && r === address;
}

const hex = (buf: ArrayBuffer) => [...new Uint8Array(buf)].map((x) => x.toString(16).padStart(2, "0")).join("");

/** Counts a claim from `clientAddress`; false when over the hourly limit. */
export async function allowReviewClaim(env: Env, clientAddress: string, now = Date.now()): Promise<boolean> {
  const since = now - 60 * 60 * 1000;
  const key = `review:${hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(clientAddress)))}`;
  const row = await env.DB.prepare("SELECT COUNT(*) AS n FROM verification_requests WHERE key = ? AND created > ?")
    .bind(key, since)
    .first<{ n: number }>();
  if ((row?.n ?? 0) >= REVIEW_CLAIMS_PER_ADDRESS) return false;
  await env.DB.prepare("INSERT INTO verification_requests (key, created) VALUES (?, ?)").bind(key, now).run();
  return true;
}

const bytes = (base64: string) => Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));

async function ensureHouse(env: Env, now: number): Promise<void> {
  await env.DB.batch([
    env.DB.prepare("INSERT INTO numbers (number, created) VALUES (?, ?) ON CONFLICT DO NOTHING").bind(
      HOUSE_NUMBER,
      now,
    ),
    env.DB.prepare(
      `INSERT INTO stations (id, number, name, kind, width, token_hash, created, verified)
       VALUES (?, ?, ?, 'bridge', 384, ?, ?, ?) ON CONFLICT DO NOTHING`,
    ).bind(HOUSE_ID, HOUSE_NUMBER, SAMPLE_FROM_NAME, `${HOUSE_ID}:no-token`, now, now),
  ]);
}

/** Sends the sample faxes, in order, to a station just claimed on the review address. */
export async function deliverSamples(env: Env, station: { id: string; number: string }, now = Date.now()) {
  await ensureHouse(env, now);
  const tids: string[] = [];
  for (const sample of SAMPLE_FAXES) {
    const faxId = crypto.randomUUID();
    const tid = crypto.randomUUID();
    const photoIds = sample.photos.map(() => crypto.randomUUID());
    for (const [n, p] of sample.photos.entries()) {
      await env.CONTENT.put(photoKey(photoIds[n] as string), bytes(p.base64), {
        httpMetadata: { contentType: p.type },
      });
    }
    await env.CONTENT.put(htmlKey(faxId), sample.html, {
      httpMetadata: { contentType: "text/html; charset=utf-8" },
    });
    await env.DB.batch([
      ...sample.photos.map((p, n) =>
        env.DB.prepare("INSERT INTO photos (id, owner, type, size, created) VALUES (?, ?, ?, ?, ?)").bind(
          photoIds[n],
          HOUSE_ID,
          p.type,
          bytes(p.base64).byteLength,
          now,
        ),
      ),
      env.DB.prepare("INSERT INTO faxes (id, sender, sender_number, photos, created) VALUES (?, ?, ?, ?, ?)").bind(
        faxId,
        HOUSE_ID,
        HOUSE_NUMBER,
        sample.photos.length,
        now,
      ),
      ...photoIds.map((p, n) =>
        env.DB.prepare("INSERT INTO fax_photos (fax_id, n, photo_id) VALUES (?, ?, ?)").bind(faxId, n, p),
      ),
      env.DB.prepare(
        "INSERT INTO transmissions (id, fax_id, station, to_number, to_handle, created) VALUES (?, ?, ?, ?, NULL, ?)",
      ).bind(tid, faxId, station.id, station.number, now),
    ]);
    tids.push(tid);
  }
  const machine = env.MACHINE.get(env.MACHINE.idFromName(station.id));
  for (const tid of tids) await machine.enqueue(tid);
  log("samples-delivered", { station: station.id, transmissions: tids.length });
}
