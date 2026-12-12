-- Handles: an opaque name for a claimed address, for links to a person
-- (docs/plans/2026-12-12-deep-links.md). 10 characters of Crockford base32,
-- upper case, made from crypto.getRandomValues; one per address, made on the
-- first claim or poll that needs it. Anyone holding a handle can fax the
-- address without learning it.
CREATE TABLE handles (
  handle TEXT PRIMARY KEY,
  number TEXT NOT NULL UNIQUE REFERENCES numbers (number),
  created INTEGER NOT NULL
);

-- The handle a sender addressed a transmission to, when `to` named one. The
-- report gives back `~` and this instead of to_number. NULL when the sender
-- gave the address itself.
ALTER TABLE transmissions ADD COLUMN to_handle TEXT;
