-- Whether an iOS install wants the INCOMING FAX alert: the app's NOTIFICATIONS
-- switch. 0 sends only the background push, which prints. Android posts its
-- own notification, so its switch stays on the phone.
ALTER TABLE push_tokens ADD COLUMN alerts INTEGER NOT NULL DEFAULT 1;
