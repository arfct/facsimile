// One Machine Durable Object per claimed machine: its queue, and the long poll that waits
// on it. SQLite-backed. The D1 rows for transmissions are updated from here so
// that queue and records change together.
//
// Attempts: each offer of a transmission to the machine is an attempt. A
// `failed` report, or a poll that arrives while a transmission is still out
// unconfirmed, puts it back at the end of the queue, so one fax that keeps
// failing does not hold up the ones behind it. There is no limit on attempts:
// a transmission is held until it prints or `expire` ends it, which the
// Worker's cron does HOLD_MS after the fax was sent (store.ts).
import { DurableObject } from "cloudflare:workers";
import { type Env, finish, log, markSent } from "./store";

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

  // Returns the next transmission ID to hand the machine, or null after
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
    // A transmission still out when the machine polls again was not confirmed.
    const out = this.item("state = 'sent'");
    if (out) await this.requeue(out, "unconfirmed");
    const next = this.item("state = 'queued'");
    if (!next) return null;
    const attempts = next.attempts + 1;
    this.ctx.storage.sql.exec("UPDATE queue SET state = 'sent', attempts = ? WHERE tid = ?", attempts, next.tid);
    await markSent(this.env, next.tid, attempts);
    log("offered", { transmission: next.tid, attempt: attempts });
    return next.tid;
  }

  // Back to the end of the queue, keeping its attempts.
  private async requeue(it: Item, reason: string): Promise<void> {
    this.ctx.storage.sql.exec("DELETE FROM queue WHERE tid = ?", it.tid);
    this.ctx.storage.sql.exec("INSERT INTO queue (tid, attempts) VALUES (?, ?)", it.tid, it.attempts);
    await this.env.DB.prepare("UPDATE transmissions SET state = 'queued', reason = ? WHERE id = ? AND state != 'done'")
      .bind(reason, it.tid)
      .run();
    log("retry", { transmission: it.tid, attempt: it.attempts });
  }

  // True if the transmission was out to this machine and is now OK.
  // `onPaper`: the machine's confirmation means a printer printed it (a Pi
  // bridge, an Epson response file), so the receipt is PRINTED as well.
  async printed(tid: string, onPaper = false): Promise<boolean> {
    const it = this.item("tid = ? AND state = 'sent'", tid);
    if (!it) return false;
    this.ctx.storage.sql.exec("DELETE FROM queue WHERE tid = ?", tid);
    await finish(this.env, tid, "OK", null, onPaper);
    return true;
  }

  // True if the transmission was out to this machine; it will be offered
  // again.
  async failed(tid: string, reason: string): Promise<boolean> {
    const it = this.item("tid = ? AND state = 'sent'", tid);
    if (!it) return false;
    await this.requeue(it, reason);
    return true;
  }

  // ---- Epson Server Direct Print (src/epson.ts). The printer cannot be
  // offered a job it may not get: the Worker draws first, then takes.

  // The transmission out to the machine, if any.
  async out(): Promise<string | null> {
    return this.item("state = 'sent'")?.tid ?? null;
  }

  // Settles the transmission still out, if any, as sent and not confirmed:
  // OK with `reason`, never offered again (the plan's decision 8: the
  // printer posts its result before asking again, so a result missing means
  // it was lost after the printer had the job). Returns its ID.
  async settleOut(reason: string): Promise<string | null> {
    const out = this.item("state = 'sent'");
    if (!out) return null;
    this.ctx.storage.sql.exec("DELETE FROM queue WHERE tid = ?", out.tid);
    await finish(this.env, out.tid, "OK", reason);
    log("unconfirmed", { transmission: out.tid, attempt: out.attempts });
    return out.tid;
  }

  // The next queued transmission, left queued.
  async peek(): Promise<string | null> {
    return this.item("state = 'queued'")?.tid ?? null;
  }

  // Hands out `tid` if it is still queued, as `offer` does.
  async take(tid: string): Promise<boolean> {
    const it = this.item("tid = ? AND state = 'queued'", tid);
    if (!it) return false;
    const attempts = it.attempts + 1;
    this.ctx.storage.sql.exec("UPDATE queue SET state = 'sent', attempts = ? WHERE tid = ?", attempts, tid);
    await markSent(this.env, tid, attempts);
    log("offered", { transmission: tid, attempt: attempts });
    return true;
  }

  // Ends a transmission as FAIL with `reason`, queued or out, without
  // offering it again. True if it was in the queue.
  async drop(tid: string, reason: string): Promise<boolean> {
    const it = this.item("tid = ?", tid);
    if (!it) return false;
    this.ctx.storage.sql.exec("DELETE FROM queue WHERE tid = ?", tid);
    await finish(this.env, tid, "FAIL", reason);
    return true;
  }

  // Ends `tid` as FAIL with `reason` if it is still queued here, never
  // offered again: the sender deleted the fax. False when it is out to the
  // machine (which has the fax and finishes it as it would) or not here.
  async cancel(tid: string, reason: string): Promise<boolean> {
    const it = this.item("tid = ? AND state = 'queued'", tid);
    if (!it) return false;
    this.ctx.storage.sql.exec("DELETE FROM queue WHERE tid = ?", tid);
    await finish(this.env, tid, "FAIL", reason);
    log("cancelled", { transmission: tid, attempt: it.attempts });
    return true;
  }

  // Ends a transmission held too long as FAIL, whether queued or out.
  async expire(tid: string): Promise<void> {
    this.ctx.storage.sql.exec("DELETE FROM queue WHERE tid = ?", tid);
    await finish(this.env, tid, "FAIL", "expired");
  }

  async depth(): Promise<number> {
    const r = this.ctx.storage.sql.exec<{ n: number }>("SELECT COUNT(*) AS n FROM queue").toArray()[0];
    return r?.n ?? 0;
  }
}
