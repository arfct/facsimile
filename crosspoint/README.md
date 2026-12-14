# CrossPoint plugin

`plugin/` is the SD-card plugin that puts a machine's newest fax on a CrossPoint e-reader's sleep screen (`docs/plans/2026-12-13-crosspoint.md`, `docs/plans/2026-12-13-reader-pairing.md`). The member copies it to the card as `/plugins/facsimile/`, over USB or through the reader's File Transfer web page. The server serves its files at <https://facsimile.fyi/crosspoint/> (copied into the Worker's static files by `server/scripts/assemble-site.mjs`), so a phone or computer can download them.

The reader pairs itself with CrossPoint's device-code sign-in: opening Home > Plugins > Facsimile shows a QR code of `https://facsimile.fyi/r/XXXX-XXXX`, the machine's phone approves it, and the reader saves its `rd_` token to `token.json` in the plugin folder. The token reads only that machine's page. `sleep.enter` downloads the page to `/sleep.bmp` with it; the catalog's one row, NEWEST FAX, does the same on demand.

The server address is written into `device.json`. To test against a local server, edit the plugin's URLs.
