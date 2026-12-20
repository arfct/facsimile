-- Live Activities (docs/plans/2026-12-20-live-activities.md): an iOS
-- install's push-to-start token, from
-- Activity<FaxActivityAttributes>.pushToStartTokenUpdates. Null when the
-- install has none, or no printer that prints faxes.
ALTER TABLE push_tokens ADD COLUMN start_token TEXT;
