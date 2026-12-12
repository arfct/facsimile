-- Claims are proven by a code texted to the number (Twilio Verify).
-- verified: when the number was proven, in ms. A station made with a code gets
-- the time of the check; one added with the token of a verified station takes
-- that station's time. NULL is a station claimed before verification existed:
-- it can receive but not send.
ALTER TABLE stations ADD COLUMN verified INTEGER;

-- One row per request for a code, for the hourly limits. key is
-- 'number:' or 'address:' and a SHA-256 hex digest: no number or address is
-- stored here. Rows older than an hour are deleted on each request.
CREATE TABLE verification_requests (
  key TEXT NOT NULL,
  created INTEGER NOT NULL
);
CREATE INDEX verification_requests_key ON verification_requests (key, created);
CREATE INDEX verification_requests_created ON verification_requests (created);
