# CrossPoint e-reader as a destination

Issue: #52. Asked for by Nicholas in Discord #a-facsimile on 2026-12-13, who chose the sleep hook.

A CrossPoint e-reader (Xteink X4, firmware 2.0.0 or later) shows the newest fax its machine received as its sleep screen. The phone stays the station: it receives, renders and confirms as it does now, and also uploads a page for the reader. The reader fetches that page each time it goes to sleep.

## What CrossPoint offers

Read at `crosspoint-reader/crosspoint-reader@342a3a1`:

- An SD-card plugin can subscribe to `sleep.enter` with a `download` handler (`docs/plugin-events.md`). At sleep entry the reader joins a saved Wi-Fi network (battery at least 20%, 10-second join), downloads to `dest`, and only then draws the sleep screen. With Sleep Screen set to Custom it draws `/sleep.bmp` first, so the page shows on the same sleep.
- Limits: 1 MB per download, four HTTP operations and 15 seconds per drain, shared across plugins.
- A download replaces `dest` only on a 2xx. Any other answer leaves the old image and keeps the event queued for the next drain; the outbox is capped at 4 KB, dropping the oldest lines.
- Template values come from a flat `config.json` in the plugin folder as `{cfg.KEY}`, inserted raw. The plugin no longer uses one: see `2026-12-13-reader-pairing.md`.
- The reader's file-transfer web server (`docs/webserver-endpoints.md`) takes `POST /mkdir` and `POST /upload?path=…&overwrite=1` on port 80, at the address its File Transfer screen shows (`crosspoint.local` where mDNS works). `GET /api/status` answers JSON with `firmwareFamily`. Its discovery listener on UDP 8134 answers `hello` with `crosspoint (on <hostname>);81`, from the reader's own address. Plugins are found under `/plugins/` and re-scanned when file transfer ends.
- The BMP reader takes 1, 2, 4, 8, 24 and 32 bits per pixel, uncompressed.
- The reader has no Bluetooth server and no way to receive a push while asleep.

## Decisions

1. **The phone renders the reader's page.** After a fax prints (or is saved, with no printer), the phone renders it again at 480 dots wide, makes a 480×800 1-bit BMP, and uploads it. The server does no rendering.
2. **The page is the top of the fax.** A fax taller than 800 dots is cropped to its first 800 rows. A shorter one sits at the top on white. 480×800 is the X4 panel in portrait. At 1 bit a page is 48,062 bytes.
3. **The server keeps one page per machine,** in R2 at `screens/<machine>.bmp`, overwritten by each upload and deleted when the reader is removed. This is the one place the server holds rendered fax content after printing: decision 4 of `2026-12-12-receipt-printers.md` (the server learns nothing about printers) still holds, but the hold-until-printed rule in `store.ts` does not cover this page.
4. **The reader gets its own token,** `rd_…`, by pairing itself (`2026-12-13-reader-pairing.md`; this replaced `POST /v1/machines/{id}/reader`). It reads that machine's screen and nothing else, because it sits in plain text on an SD card. One reader per machine; a new pairing replaces the old one.
5. **Replaced by `2026-12-13-reader-pairing.md`:** the member copies the plugin to the card from https://facsimile.fyi/crosspoint/ and the reader pairs itself by device code and QR. What follows here was the first design. **The phone installs the plugin over the reader's file-transfer server.** The member puts the reader in File Transfer mode on the same Wi-Fi network; the app makes `/plugins/facsimile/` and uploads `device.json`, `README.md` and `config.json`. The canonical files are in `crosspoint/plugin/`.
6. **Plain HTTP to the reader, by address.** The reader serves HTTP only. `crosspoint.local` does not resolve on Android (no mDNS in its resolver: a razr on Android 17 failed with "No address associated with hostname" while the reader answered at 10.0.5.219), so the address is whatever the reader's File Transfer screen shows: an IPv4 or IPv6 address, `host:port`, or a `.local` name. Both apps keep the reader's traffic on the local network: only private (RFC 1918), link-local and unique-local addresses and `.local` names are taken, and on Android the looked-up address is checked again.
   - **iOS** keeps `NSAllowsLocalNetworking` (ATS lets plain HTTP reach local IPs and `.local` names) and asks for local network access (`NSLocalNetworkUsageDescription`). URLSession as before.
   - **Android** cannot list IP ranges in a network security config, and opening cleartext for everything would cover the server API too. The reader is reached on plain sockets instead (`ReaderNet.kt`: HTTP/1.0, `Connection: close`, read to Content-Length or the close), which the cleartext policy doesn't cover; the config is back to HTTPS only. Sockets are bound to Wi-Fi when the phone lets them be; a VPN that can't be bypassed (Tailscale) refuses with EPERM and they stay on the default routes, which leave the Wi-Fi subnet on Wi-Fi.
   - **Finding the reader.** The e-reader sheet searches when it opens, and FIND READER searches again: `hello` to UDP 8134, the reader's reply's sender is asked `GET /api/status`, and the first that answers as CrossPoint fills ADDRESS (unless it was typed). `crosspoint.local` is tried when nothing answers, then the address is typed. Android sends to 255.255.255.255, the subnet's broadcast and every address of the /24 (no MulticastLock: that is for receiving multicast). iOS sends to every address of the /24 only, unicast from one UDP socket: broadcast needs the `com.apple.developer.networking.multicast` entitlement, which the app does not have.
   - **Android 17 local network protection.** Apps that target API 37 need the runtime permission `android.permission.ACCESS_LOCAL_NETWORK` (group Nearby devices) for any local network traffic. The e-reader sheet asks for it as it opens; network printers ask on SEARCH NETWORK, ADD, CHECK and PRINT TEST SHEET (docs/plans/2026-12-13-network-printers.md). Refused: NO ACCESS TO THE LOCAL NETWORK. ALLOW NEARBY DEVICES FOR FACSIMILE IN SETTINGS., with SETTINGS.

## API

All under the machine's bearer token except the reader's GETs and the pairing's start and poll. Pairing (`POST /v1/reader/pair`, `POST /v1/reader/pair/poll`, `POST /v1/machines/{id}/reader/pair`) and `GET /v1/reader/catalog` are in `2026-12-13-reader-pairing.md`; they replaced `POST /v1/machines/{id}/reader`.

- `DELETE /v1/machines/{id}/reader` → `204`. Deletes the token and the page.
- `PUT /v1/machines/{id}/reader/screen`, body `image/bmp`, at most 1,048,576 bytes, starting `BM` → `204`. `404 no-reader` when no reader is set up; the app then forgets its reader.
- `GET /v1/reader/screen.bmp` with `Authorization: Bearer rd_…` → `200 image/bmp`, `cache-control: no-store`. `404 no-screen` before the first page; `401` for any other token.

The reader fetches the same page on every sleep until a new fax replaces it. That costs one download of 48 KB per sleep; an unchanged-page answer would need a 2xx that does not replace `/sleep.bmp`, which the firmware has no form of.

## Not covered

- Faxes longer than one screen. Paging would need a folder of images and the image viewer.
- Several readers on one machine.
- A reader as its own station with no phone: that needs server rendering.
