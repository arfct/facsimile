-- A fax's record is deleted with its content once every transmission of it
-- is done. What is kept for HOLD_MS is the fax's ID and its reference
-- number, so a send retried with the same ID is not delivered twice.
CREATE TABLE fax_ids (
  id TEXT PRIMARY KEY,
  seq INTEGER NOT NULL,
  created INTEGER NOT NULL
);

-- Faxes already done: keep the IDs of those sent within the last 99 hours,
-- then delete every record of them.
INSERT INTO fax_ids (id, seq, created)
  SELECT id, seq, created FROM faxes f
  WHERE f.created > unixepoch() * 1000 - 99 * 60 * 60 * 1000
    AND NOT EXISTS (SELECT 1 FROM transmissions t WHERE t.fax_id = f.id AND t.state != 'done');

-- A fax is done when none of its transmissions is open. Deleting its done
-- transmissions first leaves that test unchanged for the statements after.
DELETE FROM transmissions WHERE state = 'done' AND fax_id IN (
  SELECT id FROM faxes f WHERE NOT EXISTS (SELECT 1 FROM transmissions t WHERE t.fax_id = f.id AND t.state != 'done'));
DELETE FROM photos WHERE id IN (
  SELECT fp.photo_id FROM fax_photos fp JOIN faxes f ON f.id = fp.fax_id
  WHERE NOT EXISTS (SELECT 1 FROM transmissions t WHERE t.fax_id = f.id AND t.state != 'done'));
DELETE FROM fax_photos WHERE fax_id IN (
  SELECT id FROM faxes f WHERE NOT EXISTS (SELECT 1 FROM transmissions t WHERE t.fax_id = f.id AND t.state != 'done'));
DELETE FROM faxes WHERE NOT EXISTS (SELECT 1 FROM transmissions t WHERE t.fax_id = faxes.id AND t.state != 'done');
