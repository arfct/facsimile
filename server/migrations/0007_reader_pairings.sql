-- Pairing a CrossPoint e-reader by device code (docs/plans/2026-12-13-reader-pairing.md).
-- The reader starts a pairing and polls with its device code, kept here only
-- as a SHA-256 hash; the phone approves the short user code (8 characters,
-- without the hyphen), which sets `machine`. The reader's rd_ token is made at
-- the poll after approval, and the row is deleted then. Rows expire after 10
-- minutes and are deleted at the next start.
--
-- Approval also replaces the machine's row in `readers` with a placeholder
-- token_hash, 'pairing:<device_code_hash>', which no token hashes to: the
-- earlier reader stops working at once, and the phone can upload the page
-- before the reader has polled. The poll swaps in the real token's hash.
CREATE TABLE reader_pairings (
  device_code_hash TEXT PRIMARY KEY,
  user_code TEXT UNIQUE NOT NULL,
  machine TEXT,
  created INTEGER NOT NULL,
  expires INTEGER NOT NULL
);
