# Sender-drawn sheets at 2x and 3x

Nicholas, in #a-facsimile (Discord thread 1584235358785376348): "think we
need a plan where senders encode the bitmap in 3x and 2x so dumb clients can
print and do background printing on mobile is very fast".

The sending phone draws each fax once at 384 and once at 576 dots and uploads
both as print-ready 1-bit rows. A receiver whose printer is one of those
widths prints the rows as they come: no renderer, no web view, no photo
download before the print. The HTML and photos still travel with the fax for
every other width and for older apps.

## What Facsimile has

Line numbers are those of `origin/main` at `388d164`.

- **Every receiver draws.** A transmission carries sanitized HTML and photo
  links (`transmissionJson`, `server/src/index.ts:979`). The iOS app fetches
  each photo, then draws the sheet in a `WKWebView` at its roll width (384)
  before it saves or prints anything (`ios/Facsimile/Machine.swift:333-344`).
  A wider printer draws it again from the kept source (`PrintWidth.rows`,
  `ios/Facsimile/Printer/PrintWidth.swift`). Android does the same with its
  `FaxRenderer.kt`.
- **The Pi** runs the renderer page in headless Chromium
  (`pi/facsimile_pi.py`, `Renderer.render`).
- **The Epson printer** (Server Direct Print) is drawn by Cloudflare Browser
  Rendering in the Worker (`server/src/epson-render.ts`), seconds a fax, on a
  binding whose plan cost was left open
  (`2026-12-20-epson-server-direct-print.md`, "Not decided here").
- **The board is 192 units wide.** The renderer lays out in board dots,
  `--d = dots / 384` CSS pixels, half a unit (`server/public/render/README.md`),
  so 384 dots is 2 dots a unit and 576 is 3. Those are the two printer widths
  in use: 58 mm printers and `escpos58` at 384; the NT-861, the TM-m30III,
  `escpos80` and the server printer at 576 (`pi/README.md`,
  `ServerPrinter.width`). The CrossPoint reader page is 480
  (`ReaderPage.width`).
- **What the sheet draws depends on the receiver.** `to.name` is the receiving
  machine's name (`r.name`, `transmissionRow`), the date is drawn in the
  renderer's local time zone, `ref` is given by the server at send, and
  `self` switches to the bare sheet. The sender's compose preview already
  draws a transmission of its own with the TO name it knows and an empty ref
  (`CoverInput.transmission`, `ios/ShareUI/CoverPreview.swift:62`).
- **Rows are the printers' own format.** Packed rows, most significant bit
  first, 1 is black, `(width + 7) / 8` bytes a row: what `GS v 0`, `GS ( L`
  and ePOS `<image>` take, and what the apps keep as `PrintRows`.

## Decisions

Made by the agent, open to change. Decisions 2, 3 and 7 change what the paper
says and are Nicholas's to settle; the rest follow from them.

1. **Two widths: 2x is 384, 3x is 576.** Any other width (the reader's 480,
   a widget, a machine claimed at another width) draws from HTML as now.
2. **One sheet per recipient address, not per machine.** The TO name on the
   paper becomes the name the sender addressed it to, the one the compose
   preview already shows, so what prints is what the sender saw. Per machine
   would cost two renders for every machine on every address and would hand
   the sender the names of the recipient's machines, which it never sees
   today. Proposed.
3. **The date is the sender's clock and zone.** A fax machine's header line
   prints the sending machine's time. Today each receiver draws its own zone.
   Proposed.
4. **Send first, draw after.** The fax is sent as today, with HTML and
   photos, plus `sheets: [384, 576]` declaring what will follow. The answer
   carries, per recipient address, the `ref` and the fields its sheet draws.
   The sender draws each address at both widths and uploads:

       PUT /api/v1/faxes/{fax}/sheets/{n}/{dots}
       Facsimile-Height: <rows>
       body: packed rows (Content-Encoding: gzip allowed)

   `n` is the recipient's index in the send's `to`. The server checks the
   sender owns the fax, `dots` was declared, and the body is
   `(dots + 7) / 8 × height` bytes. Stored in R2 at
   `sheets/<fax>/<n>/<dots>.bin` and deleted with the fax's other content.
   Cap: 2 MiB a sheet (29,127 rows at 576). A fax held for an unclaimed
   address (`pending`) keeps its sheets for whoever claims it.
5. **Release when drawn.** A transmission whose fax declared sheets is not
   offered or pushed until its sheets are all in, or 20 seconds after the
   send, whichever comes first. Then it goes out as today, with or without
   them. A send that declares nothing (older apps, any sender without a
   renderer) is released at once, as now. This keeps a push-woken phone from
   polling before the rows exist and drawing for nothing.
6. **The poll says what exists.** The transmission JSON gains
   `sheets: { "384": { "height": 1500 }, "576": { "height": 2250 } }` for the
   sheets stored, and `GET /v1/transmissions/{id}/sheets/{dots}` returns the
   rows with `Facsimile-Width` and `Facsimile-Height`. Old clients ignore the
   field.
7. **The header line is the server's, not the sender's pixels.** A sender's
   bitmap is whatever the sending app put in it, so a modified app could
   leave out or forge the line that names the sender. The render README
   relies on that line: only the server says `self`, "so no one else's fax
   can print without the line that names its sender". The sender draws the
   sheet without its TTI line; the server draws that line from the
   transmission's own fields in Integer Roboto Flex at the TTI size for each
   width (`pixelSize`, whole-dot bitmaps, so a glyph atlas per size draws it
   exactly) and puts its rows on top of the sender's. `GET .../sheets/{dots}`
   returns the joined rows. Self sends have no TTI line and are returned as
   drawn. The other choice is to trust the sender's pixels and accept that
   the TTI line is no longer a guarantee; smaller, and it can ship first,
   but the README's rule then stops being true. Proposed: the server's line,
   in step 3.
8. **Phones print the rows.** On receipt, with a sheet at the roll width
   (384) the app saves those rows as the roll picture and queues the print
   with no renderer. A printer at 576 takes the 576 sheet; `PrintWidth.rows`
   tries it before its "drawn now by the renderer" step. Photos and HTML are
   still fetched and kept as the source, after the print is queued, not
   before. With no sheet for the width, the app draws as today.
9. **Dumb clients print only rows.** A machine claimed with
   `renders: false` (a nullable `machines.renders` column) is offered a
   transmission only with a sheet at its width. One released without (decision
   5's deadline, or an old sender) is drawn by the server where it can (the
   Epson path's Browser Rendering, kept as the fallback) and otherwise failed
   with reason `no-sheet`, so the sender's report says it did not print there.
   The Epson printer and a Pi installed without Chromium are the first such
   machines.
10. **Pi.** Uses the sheet when there is one at its width; Chromium stays for
    the fallback. An install option without Chromium follows once senders on
    every app draw sheets.
11. **One render path.** The sender draws with the same `FaxRenderer` and
    renderer page the receiver uses today, so a sheet is dot for dot what the
    receiver would have drawn from the same fields.

## Size

A 2,250-row fax at 576 dots is 162,000 bytes of rows
(`2026-12-13-fast-multi-printer.md`); the same fax at 384 is 1,500 rows,
72,000 bytes. Both sheets together are 234,000 bytes before gzip. How far
gzip takes text and dithered photos is not measured; step 0 does that.

## Steps

0. **Measure.** On an iPhone and Nicholas's Android phone, for the fixtures
   in `docs/fixtures` plus an eight-photo fax: the time to draw at 384 and
   576 on the sender; the time from a push to the first byte at the printer
   with the app in the background, today and with rows; gzip sizes of both
   sheets. Also whether the share extension can draw and upload both widths
   before it is dismissed, or the app must finish the upload in a background
   `URLSession`. Results go in this file before step 1.
1. **Server.** `sheets` on send, the upload route, R2 keys and deletion, the
   release rule in the machine's Durable Object, the poll field, the sheet
   route, `machines.renders`, the `no-sheet` failure, README Receiving and
   Sending sections.
2. **Senders.** iOS and Android draw and upload after each send, with
   decisions 2 and 3.
3. **The server's TTI line.** The glyph atlas for the two TTI sizes, built
   from the font files with a script in `server/scripts/`, the strip writer,
   the forms drawn without `{tti}` when the sender draws them for upload.
4. **Receivers.** iOS and Android print rows (decision 8), the Pi
   (decision 10), the Epson path reads the 576 sheet.

## Tests

- Server (`vitest`, Workers pool): an upload with the wrong length, an
  undeclared width or another account's fax is refused; a fax with declared
  sheets is not offered until both are in, and is offered at 20 seconds
  without them; the poll lists only stored sheets; a `renders: false` machine
  is not offered a transmission with no sheet at its width; sheets are
  deleted with the fax.
- The TTI strip for a fixture transmission at 384 and 576 matches, dot for
  dot, the renderer's TTI line for the same fields
  (`scripts/check-render.mjs` gains the comparison).
- Apps: a received transmission with a 384 sheet is saved and queued with no
  renderer call (a renderer stand-in that fails the test if called); the 576
  printer takes the 576 sheet.
- On hardware: a fax sent from iOS printed on Nicholas's Android phone and
  CTP500 in the background, and on the NT-861 at 576; the time from push to
  paper against step 0's figure for today.

## Not decided here

- Decisions 2, 3 and 7 (above).
- Whether senders other than the apps (the web, if Facsimile gets a web
  sender) draw sheets. A sender without a renderer declares none and the
  fax goes out as today.
