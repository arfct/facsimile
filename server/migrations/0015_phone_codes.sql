-- Codes texted to numbers (src/phone-codes.ts), apart from email_codes: these
-- are keyed with the secret CODE_KEY and remember what the carrier of the text
-- must be told. key is HMAC-SHA-256 of the number, code_hash of the key and the
-- code: neither the number nor the code is stored. code_hash is NULL once the
-- code is used, refused or dead of wrong guesses. provider_ref is the Twilio
-- Verify verification still open for the number ('?' when its ID was never
-- learned), NULL when there is none. Rows go a minute after they expire.
CREATE TABLE phone_codes (
  key TEXT PRIMARY KEY,
  code_hash TEXT,
  expires INTEGER NOT NULL,
  wrong INTEGER NOT NULL DEFAULT 0,
  sent INTEGER NOT NULL,
  provider_ref TEXT
);
CREATE INDEX phone_codes_expires ON phone_codes (expires);
