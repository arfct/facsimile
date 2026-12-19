-- When each machine last polled, to the hour (docs/plans/2026-12-19-print-to-myself.md).
-- GET /api/v1/account/machines lists the account's machines seen in the
-- last 30 days; no machine row is ever deleted, so one replaced by a new
-- install drops out of the list this way. Null: not polled since this column.
ALTER TABLE machines ADD COLUMN seen INTEGER;
