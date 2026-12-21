-- Receipts (docs/plans/2026-12-20-viewed-printed.md): what the sender of a
-- fax is told after it reached a machine. One row per transmission, written
-- when the transmission ends OK, before the fax and its transmissions are
-- deleted. `to` is what the sender gave (the address or `~HANDLE`), as the
-- report says it; `machine` the receiving machine, which alone may add
-- `viewed` and `printed`. Times in milliseconds, null until reached; the
-- first time of each is kept. No content and no names. Deleted by the cron
-- HOLD_MS after the fax was sent (`created`).
CREATE TABLE receipts (
  transmission TEXT PRIMARY KEY,
  fax_id TEXT NOT NULL,
  sender_account TEXT NOT NULL,
  "to" TEXT NOT NULL,
  machine TEXT NOT NULL,
  delivered INTEGER NOT NULL,
  viewed INTEGER,
  printed INTEGER,
  created INTEGER NOT NULL
);
CREATE INDEX receipts_fax ON receipts (fax_id);
CREATE INDEX receipts_created ON receipts (created);
