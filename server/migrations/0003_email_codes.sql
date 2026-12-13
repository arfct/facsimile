-- Email addresses as machines (hidden). The Worker makes their codes itself,
-- so it keeps them here, hashed: key is SHA-256 of 'email:' and the address,
-- code_hash SHA-256 of the key, ':' and the code. Neither the address nor the
-- code is stored. A row lives 10 minutes (expires, ms), is deleted when used,
-- and is deleted at the fifth wrong guess (wrong). Expired rows are deleted
-- whenever a code is asked for. A new code for an address replaces its row.
CREATE TABLE email_codes (
  key TEXT PRIMARY KEY,
  code_hash TEXT NOT NULL,
  expires INTEGER NOT NULL,
  wrong INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX email_codes_expires ON email_codes (expires);
