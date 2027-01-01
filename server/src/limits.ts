// Limits on asking for codes, counted in D1 (verification_requests): each text
// costs money and a script can ask for thousands.

// Rows live an hour, or a day when the key starts with `day:`.

export interface Limit {
  /** What the log calls it. */
  by: string;
  key: string;
  max: number;
  windowMs: number;
}

export const HOUR_MS = 60 * 60 * 1000;
export const DAY_MS = 24 * HOUR_MS;

const COUNT =
  "(SELECT COUNT(*) FROM verification_requests r WHERE r.key = l.value->>'key' AND r.created > l.value->>'since')";

/**
 * Counts one request against every limit, or against none of them when any is
 * full; returns what was full, or null. One batch, so parallel requests cannot
 * pass the same last place.
 */
export async function reserve(db: D1Database, limits: Limit[], now = Date.now()): Promise<string | null> {
  const list = JSON.stringify(limits.map((l) => ({ by: l.by, key: l.key, max: l.max, since: now - l.windowMs })));
  const full = `SELECT l.value->>'by' AS by FROM json_each(?1) l WHERE ${COUNT} >= l.value->>'max'`;
  const [, over] = await db.batch<{ by: string }>([
    db
      .prepare("DELETE FROM verification_requests WHERE created <= ?1 OR (created <= ?2 AND key NOT LIKE 'day:%')")
      .bind(now - DAY_MS, now - HOUR_MS),
    db.prepare(full).bind(list),
    db
      .prepare(
        `INSERT INTO verification_requests (key, created)
         SELECT DISTINCT value->>'key', ?2 FROM json_each(?1) WHERE NOT EXISTS (${full})`,
      )
      .bind(list, now),
  ]);
  return over?.results[0]?.by ?? null;
}

/**
 * The client address to count by: an IPv6 client usually holds a whole /64, so
 * its first four groups stand for all of it.
 */
export function clientNetwork(ip: string): string {
  if (!ip.includes(":") || ip.includes(".")) return ip;
  const [head = "", tail] = ip.toLowerCase().split("::");
  const groups = (s: string) => (s ? s.split(":") : []);
  const left = groups(head);
  const right = groups(tail ?? "");
  const zeros = tail === undefined ? 0 : Math.max(0, 8 - left.length - right.length);
  const all = [...left, ...Array<string>(zeros).fill("0"), ...right];
  return `${all
    .slice(0, 4)
    .map((g) => g.replace(/^0+(?=.)/, ""))
    .join(":")}::/64`;
}
