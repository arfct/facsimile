// Shared records and state changes. Logs carry IDs only: never a number, a
// name, a code, a token or any message text.
declare global {
  namespace Cloudflare {
    interface Env {
      DB: D1Database;
      CONTENT: R2Bucket;
      ASSETS: Fetcher;
      MACHINE: DurableObjectNamespace<import("./machine").Machine>;
      // Workers secrets. Without all three nobody can claim a number.
      // TWILIO_FROM is the verified toll-free number the codes are texted from.
      TWILIO_ACCOUNT_SID?: string;
      TWILIO_AUTH_TOKEN?: string;
      TWILIO_FROM?: string;
      // "true" lets numbers be claimed; anything else allows email addresses only.
      ENABLE_PHONE?: string;
      // .dev.vars and tests only: accepted as the code when Twilio is not set.
      VERIFY_DEV_CODE?: string;
      // Cloudflare Email Sending: codes for email-address machines.
      EMAIL?: SendEmail;
      SEND_FROM_EMAIL?: string;
      // The review account's email address (src/review.ts), a var in wrangler.jsonc.
      REVIEW_ADDRESS?: string;
      // Workers secrets for push (src/push.ts); push to a platform is off
      // without its secrets. APNS_KEY_P8 is the .p8 auth key's PEM; FCM_SERVICE_ACCOUNT
      // is the Firebase service account's JSON.
      APNS_KEY_P8?: string;
      APNS_KEY_ID?: string;
      APNS_TEAM_ID?: string;
      FCM_SERVICE_ACCOUNT?: string;
      // Cloudflare Browser Rendering, which draws faxes for Epson Server
      // Direct Print machines (src/epson-render.ts).
      BROWSER?: BrowserRun;
    }
  }
}
export type Env = Cloudflare.Env;

// How long a fax is held for a machine that has not printed it: 99 hours
// from when it was sent. The cron in index.ts ends what is left as FAIL
// "expired" and deletes the content. R2's lifecycle rule (5 days) is the
// backstop behind it.
export const HOLD_MS = 99 * 60 * 60 * 1000;

export function log(event: string, ids: Record<string, string | number | null | undefined>): void {
  console.log(JSON.stringify({ event, ...ids }));
}

// The address's row in `numbers`, made when it has none, with an account of
// its own (migration 0009) that sends from it. One batch, so the account is
// made only when the address is.
export async function ensureNumber(env: Env, number: string, now = Date.now()): Promise<void> {
  const account = crypto.randomUUID().replace(/-/g, "");
  await env.DB.batch([
    env.DB.prepare(
      "INSERT INTO accounts (id, send_from, created) SELECT ?1, ?2, ?3 WHERE NOT EXISTS (SELECT 1 FROM numbers WHERE number = ?2)",
    ).bind(account, number, now),
    env.DB.prepare(
      "INSERT INTO numbers (number, created, account, joined) VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING",
    ).bind(number, now, account, now),
  ]);
}

export const htmlKey = (faxId: string) => `faxes/${faxId}.html`;
export const photoKey = (photoId: string) => `photos/${photoId}`;
// A transmission drawn for an Epson Server Direct Print machine: its packed
// 1-bit rows, with `width` and `height` in the object's custom metadata.
export const epsonKey = (tid: string) => `epson/${tid}.bin`;

export async function markSent(env: Env, tid: string, attempts: number): Promise<void> {
  await env.DB.prepare(
    "UPDATE transmissions SET state = 'sent', attempts = ?, start = COALESCE(start, ?) WHERE id = ? AND state != 'done'",
  )
    .bind(attempts, Date.now(), tid)
    .run();
}

// Ends a transmission as OK or FAIL. When no transmission of the fax is still
// queued or sent, and it is held for no unclaimed address, the fax is
// deleted: its HTML, photos and Epson drawings from R2, and every row about
// it from D1.
export async function finish(env: Env, tid: string, result: "OK" | "FAIL", reason: string | null): Promise<void> {
  const now = Date.now();
  const row = await env.DB.prepare(
    "UPDATE transmissions SET state = 'done', result = ?, reason = ?, finish = ? WHERE id = ? AND state != 'done' RETURNING fax_id",
  )
    .bind(result, reason, now, tid)
    .first<{ fax_id: string }>();
  if (!row) return;
  log(result === "OK" ? "printed" : "failed", { transmission: tid, fax: row.fax_id });
  await deleteFaxIfDone(env, row.fax_id);
}

// Keeps only the fax's ID and reference number, in fax_ids, until HOLD_MS
// after it was sent: no sender, recipient, machine or outcome.
export async function deleteFaxIfDone(env: Env, faxId: string): Promise<void> {
  const open = await env.DB.prepare(
    `SELECT (SELECT COUNT(*) FROM transmissions WHERE fax_id = ?1 AND state != 'done')
          + (SELECT COUNT(*) FROM pending WHERE fax_id = ?1) AS n`,
  )
    .bind(faxId)
    .first<{ n: number }>();
  if (open && open.n > 0) return;
  const photos = await env.DB.prepare("SELECT photo_id FROM fax_photos WHERE fax_id = ?")
    .bind(faxId)
    .all<{ photo_id: string }>();
  const tids = await env.DB.prepare(
    "SELECT t.id FROM transmissions t JOIN machines m ON m.id = t.machine WHERE t.fax_id = ? AND m.transport = 'epson-sdp'",
  )
    .bind(faxId)
    .all<{ id: string }>();
  const keys = [
    htmlKey(faxId),
    ...photos.results.map((p) => photoKey(p.photo_id)),
    ...tids.results.map((t) => epsonKey(t.id)),
  ];
  await env.CONTENT.delete(keys);
  await env.DB.batch([
    env.DB.prepare(
      "INSERT OR IGNORE INTO fax_ids (id, seq, created) SELECT id, seq, created FROM faxes WHERE id = ?",
    ).bind(faxId),
    env.DB.prepare("DELETE FROM transmissions WHERE fax_id = ?").bind(faxId),
    env.DB.prepare("DELETE FROM pending WHERE fax_id = ?").bind(faxId),
    env.DB.prepare("DELETE FROM photos WHERE id IN (SELECT photo_id FROM fax_photos WHERE fax_id = ?)").bind(faxId),
    env.DB.prepare("DELETE FROM fax_photos WHERE fax_id = ?").bind(faxId),
    env.DB.prepare("DELETE FROM faxes WHERE id = ?").bind(faxId),
  ]);
  log("fax-deleted", { fax: faxId, objects: keys.length });
}
