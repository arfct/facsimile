-- Faxes to an address nobody has claimed yet. The fax is stored as any other;
-- each unclaimed address it was sent to gets a row here instead of
-- transmissions. When a machine is claimed on the address within HOLD_MS of
-- the fax being sent, the rows become transmissions to it and are deleted.
-- The cron deletes rows for faxes sent more than HOLD_MS ago. Nothing is sent
-- to the address: no text, no mail.
CREATE TABLE pending (
  fax_id TEXT NOT NULL REFERENCES faxes (id),
  number TEXT NOT NULL,
  created INTEGER NOT NULL,
  PRIMARY KEY (fax_id, number)
);
CREATE INDEX pending_number ON pending (number);
CREATE INDEX pending_created ON pending (created);
