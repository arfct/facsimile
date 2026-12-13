# CrossPoint e-reader as a destination

Issue: #52. Asked for by Nicholas in Discord #a-facsimile on 2026-12-13, who chose the sleep hook.

A CrossPoint e-reader (Xteink X4, firmware 2.0.0 or later) shows the newest fax its machine received as its sleep screen. The phone stays the station: it receives, renders and confirms as it does now, and also uploads a page for the reader. The reader fetches that page each time it goes to sleep.

## What CrossPoint offers

Read at `crosspoint-reader/crosspoint-reader@342a3a1`:

- An SD-card plugin can subscribe to `sleep.enter` with a `download` handler (`docs/plugin-events.md`). At sleep entry the reader joins a saved Wi-Fi network (battery at least 20%, 10-second join), downloads to `dest`, and only then draws the sleep screen. With Sleep Screen set to Custom it draws `/sleep.bmp` first, so the page shows on the same sleep.
- Limits: 1 MB per download, four HTTP operations and 15 seconds per drain, shared across plugins.
- A download replaces `dest` only on a 2xx. Any other answer leaves the old image and keeps the event queued for the next drain; the outbox is capped at 4 KB, dropping the oldest lines.
- Template values come from a flat `config.json` in the plugin folder as `{cfg.KEY}`, inserted raw.
- The reader's file-transfer web server (`docs/webserver-endpoints.md`) takes `POST /mkdir` and `POST /upload?path=…&overwrite=1` at `http://crosspoint.local`. Plugins are found under `/plugins/` and re-scanned when file transfer ends.
- The BMP reader takes 1, 2, 4, 8, 24 and 32 bits per pixel, uncompressed.
- The reader has no Bluetooth server and no way to receive a push while asleep.

## Decisions

1. **The phone renders the reader's page.** After a fax prints (or is saved, with no printer), the phone renders it again at 480 dots wide, makes a 480×800 1-bit BMP, and uploads it. The server does no rendering.
2. **The page is the top of the fax.** A fax taller than 800 dots is cropped to its first 800 rows. A shorter one sits at the top on white. 480×800 is the X4 panel in portrait. At 1 bit a page is 48,062 bytes.
3. **The server keeps one page per machine,** in R2 at `screens/<machine>.bmp`, overwritten by each upload and deleted when the reader is removed. This is the one place the server holds rendered fax content after printing: decision 4 of `2026-12-12-receipt-printers.md` (the server learns nothing about printers) still holds, but the hold-until-printed rule in `store.ts` does not cover this page.
4. **The reader gets its own token,** `rd_…`, from `POST /v1/machines/{id}/reader`. It reads that machine's screen and nothing else, because it sits in plain text on an SD card. One reader per machine; a new token replaces the old one.
5. **The phone installs the plugin over the reader's file-transfer server.** The member puts the reader in File Transfer mode on the same Wi-Fi network; the app makes `/plugins/facsimile/` and uploads `device.json`, `README.md` and `config.json`. The canonical files are in `crosspoint/facsimile/`.
6. **Plain HTTP to the reader.** The reader serves HTTP only, so the iOS app keeps `NSAllowsLocalNetworking` in Release builds, where it was dropped before, and asks for local network access (`NSLocalNetworkUsageDescription`). Android allows cleartext to `crosspoint.local` only, through a network security config.

## API

All under the machine's bearer token except the reader's GET.

- `POST /v1/machines/{id}/reader` → `201 {"token": "rd_…"}`. Replaces any earlier reader.
- `DELETE /v1/machines/{id}/reader` → `204`. Deletes the token and the page.
- `PUT /v1/machines/{id}/reader/screen`, body `image/bmp`, at most 1,048,576 bytes, starting `BM` → `204`. `404 no-reader` when no reader is set up; the app then forgets its reader.
- `GET /v1/reader/screen.bmp` with `Authorization: Bearer rd_…` → `200 image/bmp`, `cache-control: no-store`. `404 no-screen` before the first page; `401` for any other token.

The reader fetches the same page on every sleep until a new fax replaces it. That costs one download of 48 KB per sleep; an unchanged-page answer would need a 2xx that does not replace `/sleep.bmp`, which the firmware has no form of.

## Not covered

- Faxes longer than one screen. Paging would need a folder of images and the image viewer.
- Several readers on one machine.
- A reader as its own station with no phone: that needs server rendering.
