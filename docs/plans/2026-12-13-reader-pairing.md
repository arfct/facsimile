# Pair a CrossPoint reader by QR code

Issue: #52. Asked for by Nicholas in Discord #a-facsimile on 2026-12-13. This plan follows `2026-12-13-crosspoint.md` and changes how a reader is set up. How the page is made and fetched stays the same.

The reader talks only to the server. The phone never connects to the reader. The plugin signs in with CrossPoint's device-code flow: the reader shows a QR code and a short code, the phone scans it and approves it, and the reader receives its `rd_` token on its next poll.

## What the firmware offers

From `crosspoint-reader` at `ed93c83` (2026-12-13): `docs/sd-plugins.md`, `docs/plugin-events.md` and `src/activities/plugins/PluginCatalogActivity.cpp`.

- A `device.json` with `"auth": {"type": "device_code"}` gets an on-device sign-in. The reader POSTs `auth.request`, reads `user_code`, `verification_uri`, `device_code`, `interval` and `expires_in` from the JSON answer, draws the verification URL as a QR code and as text with the user code, and POSTs `auth.poll` every `interval` seconds (at least 3). The poll's HTTP status is ignored. The body is read: a non-empty `access_token` is saved to the token file, and `error` set to `expired_token` or `access_denied` ends the sign-in, `slow_down` adds 5 seconds, and anything else keeps polling. Expiry is at least 60 seconds.
- The sign-in screen belongs to the catalog flow. Only a manifest with `browse.url` opens as a catalog; an events-only manifest opens its README. A missing token opens the sign-in, and a 401 or 403 from browse returns to it.
- Event handlers substitute `{token}` from the same token file, so the sleep download uses the paired token.
- Plugins have no home-screen surface. A handler's `toast` shows a popup after a successful delivery, only while a screen is up (sleep entry, a web-server session), with event variables only.

## Decisions

1. **The reader pairs itself; the app approves.** The app's install over the reader's file-transfer server goes away, with its local-network code: `ReaderInstaller.swift` and `ReaderNet.swift` on iOS, `ReaderNet.kt` and the install half of `Reader.kt` on Android. The local-network permission stays only where something else (network printers) uses it.
2. **The plugin reaches the card once, by hand.** The member copies `crosspoint/plugin/` to `/plugins/facsimile/` over USB or through the reader's File Transfer web page. The server serves the folder's files under `https://facsimile.fyi/crosspoint/` so a phone or computer can download them. Listing the plugin in CrossPoint's Plugin Hub is a later step: it needs a pull request to `crosspoint-reader/crosspoint-plugin-hub`, an outside repo, so Nicholas decides it.
3. **The server address is in `device.json`.** `config.json` goes away. Testing against a local server means editing the plugin's URLs.
4. **The catalog has one row.** `browse.url` answers the newest page as a single item, `NEWEST FAX`, with the machine's name; choosing it downloads to `/sleep.bmp`. With no page yet the list is empty. The catalog exists so the sign-in screen exists.
5. **Codes.** `user_code` is 8 characters from `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`, shown as `XXXX-XXXX`; input ignores case, spaces and hyphens. `device_code` is 32 random bytes, base64url, stored hashed. A pairing expires after 10 minutes. `interval` is 5.
6. **The QR opens the app.** `verification_uri` is `https://facsimile.fyi/r/XXXX-XXXX`. Universal Links and App Links add `/r/*`. Without the app the page says to open Facsimile on the machine's phone and shows the code. Android App Links verify only for debug builds until issue #22, so both apps also take the code typed in.
7. **Approving replaces the reader.** One reader per machine, as before: approval deletes any earlier reader and its token. The page already stored is kept.
8. **No rate limit yet.** Starting a pairing needs no token. Each start writes one row; expired rows are deleted on each start. A per-address limit is a follow-up if abuse shows.

## Server API

- `POST /v1/reader/pair` (no auth) → `200 {"device_code", "user_code": "XXXX-XXXX", "verification_uri": "https://facsimile.fyi/r/XXXX-XXXX", "interval": 5, "expires_in": 600}`.
- `POST /v1/reader/pair/poll`, body `{"device_code"}` → `400 {"error": "authorization_pending"}` until approved; `400 {"error": "expired_token"}` when expired or unknown; `200 {"access_token": "rd_…"}` once, after approval. The token is made at this poll, so the server never stores it in plain text, and the pairing row is deleted.
- `POST /v1/machines/{id}/reader/pair` (machine token), body `{"code"}` → `204`; `404 unknown-code`; `410 expired-code`.
- `GET /v1/reader/catalog` (reader token) → `200 {"items": [{"id": "newest", "title": "NEWEST FAX", "author": "<machine name>"}]}`, or `{"items": []}` before the first page; `401` for any other token.
- Unchanged: `DELETE /v1/machines/{id}/reader`, `PUT /v1/machines/{id}/reader/screen`, `GET /v1/reader/screen.bmp`.
- Removed: `POST /v1/machines/{id}/reader`. Nothing released calls it: the server with readers was never deployed.
- Migration `0007_reader_pairings.sql`: `reader_pairings (device_code_hash TEXT PRIMARY KEY, user_code TEXT UNIQUE NOT NULL, machine TEXT, created INTEGER NOT NULL, expires INTEGER NOT NULL)`.
- `GET /r/<code>`: the page for a phone without the app, in the style of `/to/` in `links.ts`.

## Apps

- The E-READER page lists the steps: copy the plugin (with the download link), turn on Settings > Connectivity > Plugins and set Sleep Screen to Custom, open Home > Plugins > Facsimile on the reader, then scan the QR with the phone's camera. Below them, a `CODE` field and `PAIR` for a typed code. A paired machine shows `REMOVE`.
- Opening `https://facsimile.fyi/r/<code>` (or `facsimile://r/<code>`) asks `PAIR THIS E-READER?` with the code and the machine's name. `PAIR` approves it, marks the reader set up and uploads the newest saved fax's page, as install did.
- An unclaimed machine can't pair: the sheet says to finish setup first.

## Not covered

- Plugin Hub listing (decision 2).
- Faxes longer than one screen, and server-side rendering: as in `2026-12-13-crosspoint.md`.
