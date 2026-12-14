-- Accounts: a group of linked addresses, one person's
-- (docs/plans/2026-12-14-linked-numbers.md). A fax to any address of an
-- account goes to every machine on every address of it, once per machine.
-- send_from is the account's default address: every fax its machines send is
-- headed with it, and its handle goes out as from.handle. An address is in
-- exactly one account; one claimed for the first time gets an account of its
-- own, and linking an address that has an account merges the two.
CREATE TABLE accounts (
  id TEXT PRIMARY KEY,
  send_from TEXT NOT NULL,
  created INTEGER NOT NULL
);

-- The address's account, and when it joined it: the account's addresses are
-- listed in that order, and removing the default makes the oldest left the
-- default.
ALTER TABLE numbers ADD COLUMN account TEXT REFERENCES accounts (id);
ALTER TABLE numbers ADD COLUMN joined INTEGER;
CREATE INDEX numbers_account ON numbers (account);

-- Every address claimed before accounts existed gets an account of its own,
-- with itself as send_from, joined when it was claimed.
INSERT INTO accounts (id, send_from, created) SELECT lower(hex(randomblob(16))), number, created FROM numbers;
UPDATE numbers SET account = (SELECT a.id FROM accounts a WHERE a.send_from = numbers.number), joined = created;
