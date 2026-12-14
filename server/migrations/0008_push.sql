-- One push token per machine (docs/plans/2026-12-14-push.md): the install's
-- APNs device token or FCM registration token. A token belongs to one
-- machine at a time, so registering it on another machine moves it. No
-- machine row is ever deleted, so none of this needs cleaning up with it; a
-- machine that leaves deletes its token with DELETE /v1/machines/{id}/push.
CREATE TABLE push_tokens (
  machine TEXT PRIMARY KEY REFERENCES machines (id),
  platform TEXT NOT NULL CHECK (platform IN ('ios', 'android')),
  token TEXT NOT NULL UNIQUE,
  environment TEXT,
  updated INTEGER NOT NULL
);
