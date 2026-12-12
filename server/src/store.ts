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
      TWILIO_ACCOUNT_SID?: string;
      TWILIO_AUTH_TOKEN?: string;
      TWILIO_VERIFY_SERVICE_SID?: string;
      // .dev.vars and tests only: accepted as the code when Twilio is not set.
      VERIFY_DEV_CODE?: string;
      // Cloudflare Email Sending: codes for email-address stations.
      EMAIL?: SendEmail;
      SEND_FROM_EMAIL?: string;
    }
  }
}
export type Env = Cloudflare.Env;

// How long a fax is held for a station that has not printed it: 99 hours
// from when it was sent. The cron in index.ts ends what is left as FAIL
// "expired" and deletes the content. R2's lifecycle rule (5 days) is the
// backstop behind it.
export const HOLD_MS = 99 * 60 * 60 * 1000;

export function log(event: string, ids: Record<string, string | number | null | undefined>): void {
  console.log(JSON.stringify({ event, ...ids }));
}

export const htmlKey = (faxId: string) => `faxes/${faxId}.html`;
export const photoKey = (photoId: string) => `photos/${photoId}`;

export async function markSent(env: Env, tid: string, attempts: number): Promise<void> {
  await env.DB.prepare(
    "UPDATE transmissions SET state = 'sent', attempts = ?, start = COALESCE(start, ?) WHERE id = ? AND state != 'done'",
  )
    .bind(attempts, Date.now(), tid)
    .run();
}

// Ends a transmission as OK or FAIL. When no transmission of the fax is still
// queued or sent, the fax's HTML and photos are deleted from R2.
export async function finish(env: Env, tid: string, result: "OK" | "FAIL", reason: string | null): Promise<void> {
  const now = Date.now();
  const row = await env.DB.prepare(
    "UPDATE transmissions SET state = 'done', result = ?, reason = ?, finish = ? WHERE id = ? AND state != 'done' RETURNING fax_id",
  )
    .bind(result, reason, now, tid)
    .first<{ fax_id: string }>();
  if (!row) return;
  log(result === "OK" ? "printed" : "failed", { transmission: tid, fax: row.fax_id });
  await deleteContentIfDone(env, row.fax_id);
}

export async function deleteContentIfDone(env: Env, faxId: string): Promise<void> {
  const open = await env.DB.prepare("SELECT COUNT(*) AS n FROM transmissions WHERE fax_id = ? AND state != 'done'")
    .bind(faxId)
    .first<{ n: number }>();
  if (open && open.n > 0) return;
  const photos = await env.DB.prepare("SELECT photo_id FROM fax_photos WHERE fax_id = ?")
    .bind(faxId)
    .all<{ photo_id: string }>();
  const keys = [htmlKey(faxId), ...photos.results.map((p) => photoKey(p.photo_id))];
  await env.CONTENT.delete(keys);
  await env.DB.prepare("UPDATE faxes SET deleted = ? WHERE id = ? AND deleted IS NULL").bind(Date.now(), faxId).run();
  log("content-deleted", { fax: faxId, objects: keys.length });
}
