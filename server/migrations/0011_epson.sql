-- Epson Server Direct Print (docs/plans/2026-12-20-epson-server-direct-print.md).
-- transport: null for a machine that polls, 'epson-sdp' for a printer that
-- fetches its own jobs from POST /v1/epson. Not a new `kind`: that is a CHECK,
-- and changing it means rebuilding the table.
ALTER TABLE machines ADD COLUMN transport TEXT;
-- The hash of the printer's own credential (`ep_` and 24 characters), which
-- Web Config sends as its ID. Null for every other machine.
ALTER TABLE machines ADD COLUMN epson_key_hash TEXT;
CREATE UNIQUE INDEX machines_epson_key ON machines (epson_key_hash);
-- Failed attempts to draw a transmission for such a printer. At
-- EPSON_RENDER_TRIES it ends as FAIL, reason `render`.
ALTER TABLE transmissions ADD COLUMN render_failures INTEGER NOT NULL DEFAULT 0;
