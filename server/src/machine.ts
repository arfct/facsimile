// One Machine per station: the station's queue, and the long poll that waits
// on it. SQLite-backed. The D1 rows for transmissions are updated from here so
// that queue and records change together.
//
// Attempts: each offer of a transmission to the station is an attempt. A
// `failed` report, or a poll that arrives while a transmission is still out
// unconfirmed, offers it again. After the third attempt the next failure is
// final: the transmission ends as FAIL.
import { DurableObject } from "cloudflare:workers";
import { type Env, finish, log, MAX_ATTEMPTS, markSent } from "./store";

interface Item {
  tid: string;
  attempts: number;
  state: "queued" | "sent";
}

export const MAX_WAIT_SECONDS = 25;

export class Machine extends DurableObject<Env> {
  private waiters = new Set<() => void>();

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    ctx.storage.sql.exec(
      `CREATE TABLE IF NOT EXISTS queue (
        seq INTEGER PRIMARY KEY AUTOINCREMENT,
        tid TEXT NOT NULL UNIQUE,
        attempts INTEGER NOT NULL DEFAULT 0,
        state TEXT NOT NULL DEFAULT 'queued'
      )`,
    );
  }

  private item(where: string, ...args: (string | number)[]): Item | null {
    const rows = this.ctx.storage.sql
      .exec<{ tid: string; attempts: number; state: string }>(
        `SELECT tid, attempts, state FROM queue WHERE ${where} ORDER BY seq LIMIT 1`,
        ...args,
      )
      .toArray();
    const r = rows[0];
    return r ? { tid: r.tid, attempts: r.attempts, state: r.state === "sent" ? "sent" : "queued" } : null;
  }

  async enqueue(tid: string): Promise<void> {
    this.ctx.storage.sql.exec("INSERT OR IGNORE INTO queue (tid) VALUES (?)", tid);
    const wake = [...this.waiters];
    this.waiters.clear();
    for (const w of wake) w();
  }

  // Returns the next transmission ID to hand the station, or null after
  // waiting up to `wait` seconds with nothing to give.
  async poll(wait: number): Promise<string | null> {
    const seconds = Math.max(0, Math.min(MAX_WAIT_SECONDS, wait));
    const deadline = Date.now() + seconds * 1000;
    for (;;) {
      const tid = await this.offer();
      if (tid) return tid;
      const left = deadline - Date.now();
      if (left <= 0) return null;
      await new Promise<void>((resolve) => {
        const done = () => {
          clearTimeout(timer);
          this.waiters.delete(done);
          resolve();
        };
        const timer = setTimeout(done, left);
        this.waiters.add(done);
      });
    }
  }

  private async offer(): Promise<string | null> {
    for (;;) {
      // A transmission still out when the station polls again was not confirmed.
      const out = this.item("state = 'sent'");
      if (out && out.attempts >= MAX_ATTEMPTS) {
        this.ctx.storage.sql.exec("DELETE FROM queue WHERE tid = ?", out.tid);
        await finish(this.env, out.tid, "FAIL", "unconfirmed");
        continue;
      }
      const next = out ?? this.item("state = 'queued'");
      if (!next) return null;
      const attempts = next.attempts + 1;
      this.ctx.storage.sql.exec("UPDATE queue SET state = 'sent', attempts = ? WHERE tid = ?", attempts, next.tid);
      await markSent(this.env, next.tid, attempts);
      log("offered", { transmission: next.tid, attempt: attempts });
      return next.tid;
    }
  }

  // True if the transmission was out to this station and is now OK.
  async printed(tid: string): Promise<boolean> {
    const it = this.item("tid = ? AND state = 'sent'", tid);
    if (!it) return false;
    this.ctx.storage.sql.exec("DELETE FROM queue WHERE tid = ?", tid);
    await finish(this.env, tid, "OK", null);
    return true;
  }

  // "queued" if it will be offered again, "FAIL" if that was the last
  // attempt, null if the transmission was not out to this station.
  async failed(tid: string, reason: string): Promise<"queued" | "FAIL" | null> {
    const it = this.item("tid = ? AND state = 'sent'", tid);
    if (!it) return null;
    if (it.attempts >= MAX_ATTEMPTS) {
      this.ctx.storage.sql.exec("DELETE FROM queue WHERE tid = ?", tid);
      await finish(this.env, tid, "FAIL", reason);
      return "FAIL";
    }
    this.ctx.storage.sql.exec("UPDATE queue SET state = 'queued' WHERE tid = ?", tid);
    await this.env.DB.prepare("UPDATE transmissions SET state = 'queued', reason = ? WHERE id = ?")
      .bind(reason, tid)
      .run();
    log("retry", { transmission: tid, attempt: it.attempts });
    return "queued";
  }

  async depth(): Promise<number> {
    const r = this.ctx.storage.sql.exec<{ n: number }>("SELECT COUNT(*) AS n FROM queue").toArray()[0];
    return r?.n ?? 0;
  }
}
