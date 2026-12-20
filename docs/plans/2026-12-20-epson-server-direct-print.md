# Epson Server Direct Print

Nicholas, in [#a-facsimile](https://discord.com/channels/840947110262341633/1583712145475108965):
"This device has server direct print. Do you know how we could use it?",
then "Make a plan".

The TM-m30III can fetch its own print jobs from a web server. This plan makes
the printer a Facsimile machine of its own: the Worker queues faxes for it as
it does for a phone or a Pi, and the printer collects and prints them with no
phone or Pi awake on its network.

## What the printer does

From Epson's documents. None of this has been checked on a TM-m30III yet;
step 0 does that.

- The TM-m30III Technical Reference Guide (rev E) lists Server Direct Print
  and Status Notification under TM-Intelligent functions. Both are set in
  Web Config, the printer's own web page, under Server Direct Print: up to
  three servers, each with a URL, an interval in seconds, an ID, a password,
  URL Encode, a name, and Server Authentication (certificate checks for
  HTTPS). Source: TM-m30III/m50II/P20II/P80II Web Config Reference Guide
  rev G, 11.5.
- The interval is the wait between the end of one exchange and the start of
  the next. The TM-i WebConfig API manual gives 1 to 86400 seconds; the
  TM-m30III range is not documented in what I read.
- Each exchange is an HTTP POST, `application/x-www-form-urlencoded`
  (Server Direct Print User's Manual rev K):
  1. `ConnectionType=GetRequest&ID=<id>&Name=<name>`. The server answers
     `200` with an empty body for nothing to print, or `text/xml` holding
     `<PrintRequestInfo Version="3.00">` with one or more `<ePOSPrint>`
     blocks. Each has `<Parameter>` (`devid` `local_printer`, `timeout` in
     ms, `printjobid`) and `<PrintData>` holding an ePOS-Print XML
     `<epos-print>` document.
  2. After printing, `ConnectionType=SetResponse&ID=<id>&ResponseFile=<xml>`.
     The `ResponseFile` is `<PrintResponseInfo>` with, per job, the
     `printjobid` and `<response success="true|false" code="…" status="…">`.
     A request the printer rejects whole comes back as
     `<ServerDirectPrint><Response Success="false">` with an `ErrorSummary`
     such as `Data size is exceeded`. The server answers `200`, empty.
  3. A failed exchange is tried again after the interval.
- ePOS-Print XML prints a raster with `<image width height mode="mono">`:
  1 bit a dot, rows padded to whole bytes, most significant bit first,
  base64. Width and height go to 65535. `<cut type="feed"/>` cuts.

## What Facsimile has

- The Worker queues one transmission per machine. `GET
  /v1/machines/{id}/poll` hands one out, `POST /v1/transmissions/{id}/printed`
  or `/failed` settles it, and a poll while one is out unconfirmed puts it
  back at the end of the queue with reason `unconfirmed` (`server/README.md`,
  Receiving). A fax is held 99 hours (`HOLD_MS`).
- A machine is `kind` `phone` or `bridge` (`migrations/0001_init.sql`, a
  `CHECK`). A bridge claims an address with the token of a machine already on
  it (`claim` in `src/index.ts`); the Pi does this.
- Transmissions carry HTML and photo links. Every client draws them with the
  renderer at `/render/` (`public/render/README.md`) at its own width and
  thresholds at 128. The Pi runs that page in headless Chromium. The Worker
  draws nothing.
- Tokens are `fx_` and 43 base64url characters, 46 in all.

## Decisions

Made by the agent, open to change.

1. **The printer is a machine on the account.** It is claimed as a `bridge`,
   width 576, named `TM-M30III`, by a phone already on the address, the way
   the Pi is. A nullable column `machines.transport`, set to `epson-sdp`,
   marks it; no new `kind`, because changing the `CHECK` means rebuilding the
   table. It receives what any machine on the address receives, and appears
   in the account's machine list.
2. **One endpoint, `POST https://print.facsimile.fyi/v1/epson`.** It reads
   `ConnectionType` and dispatches `GetRequest` and `SetResponse`. The URL
   carries no secret, so nothing secret lands in request logs.
3. **The ID field holds the machine's token.** The printer sends it in the
   POST body, which Cloudflare does not log. If Web Config's ID field is
   shorter than 46 characters (step 0), the fallback is a second credential
   for this machine only, `ep_` and 24 characters, stored hashed beside
   `token_hash`. The password field and HTTP authentication are not used,
   because which scheme the printer sends is not documented in what I read.
4. **The Worker draws the fax.** Cloudflare Browser Rendering loads `/render/`
   at 576 dots, the same call the Pi makes, takes a screenshot, thresholds it
   at 128, and packs it as `<image>`. The paper matches the apps and the Pi.
   The alternative, porting the renderer to run without a browser, means
   maintaining a second renderer for one printer; rejected.
5. **Draw when queued, not when asked.** When a transmission is queued for an
   `epson-sdp` machine, `ctx.waitUntil` renders it and stores the bitmap in
   R2 at `epson/<transmission id>.bin`, deleted with the fax's other content.
   `GetRequest` sends what is stored and renders only if it is missing. The
   printer's wait for a response is not documented, and a render takes
   seconds.
6. **One fax a request.** Each `GetRequest` hands out at most one
   transmission, as one `<ePOSPrint>` with `printjobid` set to the
   transmission id, `timeout` 60000, the image in bands of 1024 rows, then a
   cut. A long fax that hits `Data size is exceeded` is failed with that
   reason, not retried; step 0 finds the limit.
7. **Settling.** `SetResponse` with `success="true"` for the job's id marks it
   printed. `success="false"` marks it failed with the `code` as reason, and
   the existing rules put it back in the queue. A `ServerDirectPrint`
   rejection is a failure with its `ErrorSummary`.
8. **A lost result is not printed again.** The printer posts the result
   before its next `GetRequest`, and retries that post. A `GetRequest` that
   arrives while a transmission is still out means the result was lost after
   the printer had the job, so for `epson-sdp` machines the transmission is
   settled as `sent-unconfirmed` and not re-queued. This is the rule from the
   print-once plan (`2026-12-19-print-once-nearest.md`) for a fully sent job:
   at most once. A response lost on the way to the printer loses that fax on
   this machine; the journal shows `SENT, NOT CONFIRMED`.
9. **Interval 5 seconds, then try holding the request.** 5 seconds is 17,280
   requests a day a printer, each an indexed lookup. Step 0 tests whether the
   printer waits for a held response; if it waits 25 seconds, `GetRequest`
   holds like `poll?wait=25` and the interval drops to 1, so a fax prints
   within a second or two of arriving.
10. **Setup is in the apps.** Under the printer list, `ADD BY SERVER` claims
    the machine and shows the URL, the ID with a COPY button, the interval,
    and the steps: open `http://<printer address>/` in a browser, sign in,
    TM-Intelligent, Server Direct Print, fill in Server 1, check Server
    Authentication, Set. The status line under it reads `WAITING FOR THE
    PRINTER` until the first `GetRequest`, then `CONNECTED`. Filling Web
    Config from the app is left out: the TM-m30III's admin password and
    whether it has the TM-i WebConfig API (`config_server_direct_print.cgi`)
    are unknown.
11. **One printer, two paths, two prints.** A printer set up this way and also
    on a phone's printer list prints every fax twice, because the server sends
    one transmission per machine. Setup turns PRINTS FAXES off on that phone's
    entry for the same printer when it can match it (same serial from
    `GS I`, or same address), and says so.
12. **Status Notification later.** The printer can post its status (paper,
    cover, errors) on its own interval. It would fill the account's machine
    list with `NO PAPER` and the like. Not in this plan's first PR.
13. **The Pi and the phone paths do not change.**

## Steps

0. **Probe, on the printer.** Needs the TM-m30III and a member at it.
   A branch preview Worker exposes `POST /v1/epson/probe`, which logs each
   request's headers and form fields (the ID value is logged as its length
   only) and answers a fixed one-band test image and a cut. Record: the ID
   field's length limit, the interval range, the `Name` field, whether
   HTTPS with Server Authentication works against `print.facsimile.fyi`,
   whether a 25-second held response is waited for, the response size limit
   (send 576 by 1024, 4096, 16384 rows), and a real `SetResponse` for a
   printed job, an open cover and no paper. Results go in this file before
   step 1.
1. **Server.** Migration for `transport`, claim accepts it, `/v1/epson`,
   the XML writer and form reader in `src/epson.ts`, Browser Rendering
   binding, R2 bitmaps, settling rules, README Receiving section.
2. **Apps.** `ADD BY SERVER` on iOS and Android, with the duplicate rule.
3. **Status Notification**, if wanted after 1 and 2 are in use.

## Tests

- `src/epson.ts`: the image packing (rows padded, MSB first) against a known
  8 by 3 image (`o3cY`, from Epson's manual); band splitting; XML escaping;
  parsing the three `ResponseFile` shapes from the manual and from step 0.
- Worker tests (`vitest` with the Workers pool, as the existing ones):
  `GetRequest` with nothing queued is `200` empty; with a fax it hands out one
  with `printjobid` equal to the transmission id; `SetResponse` success marks
  it printed; failure re-queues; a second `GetRequest` with one out settles it
  `sent-unconfirmed` and hands out the next; a wrong ID is `401` and hands out
  nothing; a `phone` machine's token is refused.
- Rendering: a fixture transmission rendered through Browser Rendering in
  `wrangler dev --remote` matches the Pi's PNG for the same fixture, bit for
  bit, or the difference is explained.
- On the printer, after step 1: a text fax, a photo fax, a fax longer than
  one band, two faxes sent together (two exchanges, two prints, in order),
  the printer unplugged with a fax queued (prints when it is back), and the
  network cut while a job prints.

## Not decided here

- Sender-drawn sheets (`2026-12-20-sender-drawn-sheets.md`) would give this
  path a 576-dot bitmap from the sender and leave Browser Rendering as the
  fallback.

- Whether Browser Rendering is on the Artifact Cloudflare plan, and its cost
  at Facsimile's volume. Checked in step 1 before the binding is added.

## As built

Step 1, the server, on branch `epson-server-direct-print`. Step 0 has not
been run: nothing here has met a real TM-m30III.

- **Decision 3 changed.** The ID field does not hold the machine's token. The
  claim issues a credential of the printer's own, `ep_` and 24 base64url
  characters (18 random bytes), 27 in all, because Web Config's ID limit is
  unknown and Epson's other ID fields stop at 30. Only its SHA-256 is kept,
  in `machines.epson_key_hash` (unique). It is returned once, as `epson_id`.
- **Claim contract.** `POST /api/v1/machines` with a phone's bearer token and
  `{ name, number, kind: "bridge", width: 576, transport: "epson-sdp" }`;
  `201` is the usual claim plus `transport` and `epson_id`. Another
  `transport` is `400` `bad-transport`; `epson-sdp` with another kind is
  `400` `bad-kind`, with another width `400` `bad-width`. A claim by code
  works too.
- **`printjobid`.** Epson allows 1 to 30 characters of `A-Z a-z 0-9 _ - .`;
  a transmission ID is 36. The job ID is the UUID's 16 bytes in base64url,
  22 characters, mapped back on `SetResponse`.
- **Settling (decision 8).** A transmission still out at `GetRequest` ends
  `OK` with reason `sent-unconfirmed` (the result column has no third value);
  the journal adds `unconfirmed: true` for it. Only for `epson-sdp`; the poll
  keeps re-queuing. Not re-queued, not printed twice.
- **Rejections (decisions 6 and 7).** `Data size is exceeded` ends the job
  `FAIL`, reason `epson:Data size is exceeded`; any other
  `ServerDirectPrint` rejection re-queues with `epson:<summary>`. A job
  failure re-queues with `epson:<code>`.
- **Drawing (decisions 4 and 5).** `@cloudflare/puppeteer` 3.0.0 with the
  `browser` binding `BROWSER`, and the `nodejs_compat` compatibility flag,
  which it needs. The threshold and packing run in the page, on a canvas, so
  the Worker has no PNG decoder. Luminance is PIL's `L` (ITU-R 601), black
  below 128, as the Pi. A draw that fails leaves the job queued and the
  request empty; the third failure (`transmissions.render_failures`) ends it
  `FAIL`, reason `render`. The draw at send time and the one at
  `GetRequest` can run at once for the same job; both store the same bitmap.
- **Feed.** `<feed line="3"/>` before `<cut type="feed"/>`, as the apps'
  footer (`ESC d 3`, then feed and cut).
- **Migration** `0011_epson.sql`: `machines.transport`,
  `machines.epson_key_hash` with a unique index, and
  `transmissions.render_failures`.
- **Checked.** Vitest with the renderer stubbed. Locally, `wrangler dev`'s
  local Browser Run drew a real stamp fax from `https://facsimile.fyi/render/`
  at 576 by 603 dots, handed out as XML, and a `SetResponse` settled it `OK`.
  Not compared bit for bit with the Pi; not run on Cloudflare; Browser
  Rendering's plan and cost are still open.
