-- Faxes sent in an iMessage (docs/plans/2027-01-01-messages-faxes.md). Such
-- a fax has no address: the message carries its ID and a secret, and whoever
-- holds the secret can read it and, with a machine, print it. `prints` is how
-- many accounts may, one for each other person in the thread. The secret is
-- kept only as a SHA-256. A row outlives its fax, until the cron deletes it
-- HOLD_MS after the fax was sent, so a bubble can still say what became of
-- it; so neither table references `faxes`.
CREATE TABLE fax_links (
  fax_id TEXT PRIMARY KEY,
  secret_hash TEXT NOT NULL,
  prints INTEGER NOT NULL,
  created INTEGER NOT NULL
);
CREATE INDEX fax_links_created ON fax_links (created);

-- The accounts that pressed PRINT. `id` ties a claim to the transmissions
-- made with it in one batch.
CREATE TABLE link_claims (
  id TEXT PRIMARY KEY,
  fax_id TEXT NOT NULL,
  account TEXT NOT NULL,
  created INTEGER NOT NULL,
  UNIQUE (fax_id, account)
);

-- 1 on a fax sent in a message. Its sender is told `MESSAGES` where another
-- fax's is told the address, never who printed it.
ALTER TABLE faxes ADD COLUMN linked INTEGER NOT NULL DEFAULT 0;
