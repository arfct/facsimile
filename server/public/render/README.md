# Renderer

`index.html` draws one transmission as a 1-bit sheet at a machine's width.

```js
await window.facsimile.render(transmission, { dots: 384, photos: [url, ...] })
// -> { width: 384, height: 691 }
```

- `dots` is any whole number from 32 to 4096. A non-integer is rounded. The
  page lays out in board dots (`--d` = `dots / 384` CSS pixels, half a unit)
  and rounds box heights, rules and gaps to whole device dots, so scales that
  are not whole numbers (360, 512, or a widget's width) still draw sharp rules.
  "1 dot" rules are 1 CSS pixel at every width.
- After the promise resolves, the document is exactly `width` by `height` CSS
  pixels. Capture it at one image pixel per CSS pixel.
- In a `WKWebView` the page posts `{ width, height }` to
  `window.webkit.messageHandlers.facsimile`. In an iframe it posts
  `{ facsimile: { width, height }, fits }` to the parent.
- `window.facsimile.last.fits` lists the solved fitted lines of the last
  render. Each fitted element also carries a `data-solved` attribute.

## Loading from file://

The page loads only with relative URLs and never calls `fetch()`. The form
templates and the payload allowlist are in `bundle.js`, a classic script that
`scripts/build-forms.mjs` generates from `../forms/*.html` and
`../../src/allow.json`. Run `npm run forms` after editing a form or
`../forms/forms.json`; `npm run check` fails if `bundle.js` or the manifest
is stale or a form's stylesheet is not linked from `index.html`.

Photos are passed as URLs. From a file:// page, pass `data:` or `blob:` URLs:
the page reads the photo's pixels to dither it, and a file:// image would
taint the canvas. The Content Security Policy allows images from `'self'`,
`data:` and `blob:` only.

The Content Security Policy is `default-src 'none'`, with scripts, styles and
fonts from `'self'` only. There is no inline script or style in the page.
Styles set from script go through the CSSOM, which the policy allows.

## Pixelated text

Chosen: an SVG filter applied with CSS `filter: url(#mono)` on `#sheet`. It
converts to luminance with `feColorMatrix`, then thresholds at 50% with
`feComponentTransfer` and `type="discrete" tableValues="0 1"` on R, G and B.
Text, rules, the chart and the dithered photos all pass through it.

Verified: captured at device scale 1, every pixel of the 01, 05 and 10 sheets
at 100, 191, 250, 333, 384, 460, 576 and 1000 dots is pure black or pure
white, in Chrome 158 and in Playwright's WebKit 27.2 (macOS), both loading the
page from a file:// URL. In the same captures the 1-dot rules of sheet 01 are
one pixel thick at every one of those widths.

Rejected or not used:

- `filter: grayscale(1) contrast(N)`: a pixel at exactly the midpoint stays
  grey, so it is not guaranteed 1-bit.
- `-webkit-font-smoothing: none`: honoured only by WebKit on macOS, not by
  iOS or Chrome, and it does not affect rules or images.
- Drawing the sheet into a canvas and thresholding there: a DOM tree cannot
  be drawn into a canvas without SVG `foreignObject`, which taints the
  canvas in WebKit.

Not verified: the filter in a `WKWebView` on an iPhone. The machine
thresholds its capture as well, so a web view that ignores the filter still
prints 1-bit, with rougher letterforms.

## Small type

Small type is set in Integer Roboto Flex and Integer Roboto Flex Compact
(`fonts/IntegerRobotoFlex-VF.woff2`, `fonts/IntegerRobotoFlexCompact-VF.woff2`, built by
arfct/integer at commit `e8ed83f` from Roboto Flex; license in
`fonts/OFL-IntegerRobotoFlex.txt`). Each is a variable font with a stepped `opsz`
axis holding one bitmap drawing per whole pixel size from 7 to 26, and a
`wght` axis with Regular (400), Medium (500) and Bold (700).

A drawing prints as its exact bitmap when the font size is a whole number of
dots, `font-optical-sizing` is `auto`, and its text starts on a whole dot.
`render()` sets one size per role and head as custom properties on the root:
`--px-tti-size`, `--px-value-size`, `--px-text-size`, `--px-row-size` and
`--px-label-size`. A size is the role's board size times `dots / 384`, rounded
down and kept within 7 to 26 (`window.facsimile.pixelSize(board, dots)`), with
the agreed exceptions in `PIXEL_AGREED`; `window.facsimile.pixelSizes(dots)`
returns all five. After layout, `render()` moves each element whose text is
Integer Roboto Flex by the fraction of a dot its text is off, across and down.
`window.facsimile.last.pixel` holds the sizes for the sheet just drawn and
`.tti` the TTI line's size and text.

The rules for these roles turn off smoothing, kerning, synthetic bold and
tracking other than whole dots. Rendered through this page at 360, 384, 512
and 576 dots, every Integer Roboto Flex character of every form matches its source
bitmap dot for dot in Chromium, in WebKit, and in WebKit captured at 3x with
smoothing off and reduced 3 by 3 (2026-12-19). With smoothing on, as iOS
draws, sizes 11, 13, 17, 22 and 25 are not exact. At 192 two characters are
not exact; 192 is not a product head.

## Fitted lines

Solved in the page as in `docs/design/cover-sheets.md`: bisect
`font-variation-settings: "wdth"` at the start size; step the size down by 1
while too wide at the floor; step up by 1 to `data-grow` while too narrow at
the ceiling (`data-max-wdth`, default 151); then add tracking. The solve is in
board dots and the target is the line's box width divided by `--d`.

Ink width is the DOM advance of the shaped line (kerning on, measured with
`getBoundingClientRect` in a hidden span) less the first glyph's left side
bearing and the last glyph's right side bearing. The bearings come from a
canvas raster of the single glyph with a `FontFace` whose `stretch` and
`weight` descriptors set the axes. Canvas `measureText` bounding boxes are not
used because WebKit returns the advance there.

Solved in the page (Chrome 158 / WebKit 27.2), against the table in
`cover-sheets.md` ("Range tested", made with `tools/fit.py`). Target 368,
start size 96, grow to 220; `MIKE` has target 320 and `wdth` capped at 90.

| Line          | Weight | Table `wdth` / size | Chrome      | WebKit      |
| ------------- | ------ | ------------------- | ----------- | ----------- |
| `BARTHOLOMEW` | 800    | 26.1 / 81           | 26.0 / 81   | 26.0 / 81   |
| `ALASTAIR`    | 900    | 56.4 / 96           | 56.3 / 96   | 56.2 / 96   |
| `NICHOLAS`    | 700    | 80.0 / 96           | 80.0 / 96   | 80.0 / 96   |
| `JONATHAN`    | 400    | 94.3 / 96           | 94.2 / 96   | 94.2 / 96   |
| `MIKE`        | 1000   | 88.7 / 127          | 88.5 / 127  | 88.5 / 127  |
| `INES`        | 800    | 150.3 / 122         | 150.9 / 130 | 150.8 / 130 |
| `JOSH`        | 200    | 150.3 / 124         | 150.2 / 124 | 150.2 / 124 |

`wdth` differs by 0.2 or less except `INES`, which the page grows to 130
where the table has 122. Both are at the `wdth` ceiling, where width barely
changes with `wdth`, so a small difference in measured ink (browser shaping
and canvas bearings against HarfBuzz outlines) moves the size step. Not
investigated further.

## Templates

`../forms/<form>.html` holds a `<template>`; `../forms/<form>.css` styles it,
scoped by `#sheet[data-form="<form>"]`. Attributes in a template:

| Attribute                    | Meaning                                                                                                                      |
| ---------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `data-fit="TEXT {slot}"`     | A fitted line. `data-wght`, `data-size` (start size), `data-opsz` (default from the size rule), `data-grow`, `data-max-wdth` |
| `data-text="... {slot} ..."` | Filled text                                                                                                                  |
| `data-slot="re"`             | The payload's `h1`, upper case                                                                                               |
| `data-slot="message"`        | The rest of the payload                                                                                                      |
| `data-check="name"`          | A check box, on when `name` is in the payload's `data-checks`                                                                |
| `data-if="re"`               | Removed when the payload has no `h1`                                                                                         |
| `canvas.chart`               | The resolution chart, drawn in device dots                                                                                   |
| `canvas.qr`                  | The sender's link as a QR code, drawn in whole device dots per module by `qrcodegen.js`                                      |

Slots: `{tti}`, `{to.name}`, `{to.number}`, `{from.name}`, `{from.number}`,
`{date}` (`12 DEC 2026  09:14`), `{day}` (`12 DEC 2026`), `{pages}` and
`{page}` (two digits), `{ref}`, `{link}` and `{link.text}`. Also `{time}`
(`09:14`), `{start}` (`12-12 09:14`, 06's START row), `{pages.n}` and
`{page.n}` (no leading zero), `{pages.word}` and `{page.word}` (`THREE`, 06's
PAGE ONE OF THREE) and `{pages.unit}` (`PAGE` or `PAGES`). Dates are drawn in the renderer's local time
zone. Numbers in `+1` E.164 form are grouped as `+1 510 555 0188`; others are
printed as given. An email address (a hidden kind of machine) is printed
upper case, and one over 24 characters keeps its first 9 and last 12 around
`...` so it fits the FAX NO. field and the TTI line at any width
(`scripts/check-render.mjs`). `pages` and `page` are optional transmission fields and
default to 1.

`{link}` is the sender's link (`HTTPS://FACSIMILE.FYI/TO/<HANDLE>/<NAME>`,
`formatLink` in `render.js`), built from `from.handle` and `from.name`. It is
empty when the payload's `data-checks` has no `reply` or the handle is not 10
characters of Crockford base32, so `data-if="link"` drops the part.
`{link.text}` is the same with a break opportunity after the handle.
`window.facsimile.last.qr` reports the code's version, modules, dots per
module and mode. `qrcodegen.js` is Project Nayuki's QR Code generator, MIT
License, vendored as a classic script and excluded from Biome.

### Adding a template

1. Write `../forms/<id>.html` and `../forms/<id>.css`. The id is the
   payload's `data-form`: lower case letters, digits and hyphens, never
   renamed once shipped.
2. Link the stylesheet from `index.html`.
3. Add `{ "id": "<id>", "label": "<PICKER LABEL>" }` to
   `../forms/forms.json` where the form goes in the pickers. The pickers
   follow this file's order; the board's numbers do not set it.
4. Run `npm run forms`, which writes `bundle.js` and the manifest.

`npm run check` fails when a template is missing from `forms.json`, when
`forms.json` lists an id with no template, and when a stylesheet names a font
that is not in the font library (see "The package").

To take a form out of the pickers, set `"offered": false` on its entry. Keep
the template and stylesheet: faxes already sent name it, and a receiver still
draws it. A seasonal form is offered and withdrawn this way, by a deploy.

### Forms

Every sheet on the board is a form, keyed by the payload's `data-form`. Each
template's comment says what the board shows that a payload does not carry,
and what it was mapped to or dropped
([cover-sheets.md](../../../docs/design/cover-sheets.md#in-the-renderer)).

| `data-form` | Sheet                   | Check boxes                     |
| ----------- | ----------------------- | ------------------------------- |
| `standard`  | `01 Standard`           | urgent, reply, review, no-reply |
| `banner`    | `02 Banner and grid`    | urgent, reply, review, comment  |
| `urgent`    | `03 Urgent`             | reply                           |
| `light`     | `04 Light`              |                                 |
| `addressed` | `05 Addressed`          |                                 |
| `count`     | `06 Page count`         |                                 |
| `inverse`   | `07 Inverse block`      |                                 |
| `attention` | `08 Attention slip`     |                                 |
| `poster`    | `09 Three-line poster`  |                                 |
| `stamp`     | `10 Stamp`              | keep, reply, pass-on, shred     |
| `routing`   | `11 Routing slip`       |                                 |
| `phone`     | `12 While you were out` | faxed, reply, again, urgent     |
| `gift`      | `13 Gift tag`           | wait, care, reply               |

`_plain.html` is the sheet for a payload with no `data-form`: the TTI line and
the payload, drawn with the base stylesheet.

### Self sends

A transmission with `self: true` was sent to an address of the sender's own
account (MYSELF, [print-to-myself](../../../docs/plans/2026-12-19-print-to-myself.md)).
It is drawn on `_bare.html`, the payload alone: no TTI line, no rule, and no
form, whatever `data-form` the payload names. The sheet's `data-form` is
`bare`. Only the server sets `self` on a poll; a phone sets it on a sheet it
draws itself for one of its own printers. `?sample=self` shows one.

### Attached faxes

A payload may carry faxes that are forwarded or sent again, each a later
`article` with `data-attached`
([the payload](../../../docs/plans/2026-12-29-forward-and-resend.md#the-payload-exactly)).
`render()` draws them down one strip:

1. The sender's own sheet, unless its `article` is empty: no `data-form` and
   no text or image.
2. For each attached fax that is not empty, `_attached.html` (the current
   transmission's TTI line, then `FORWARDED BY <NAME>` or `SENT AGAIN`), then
   the original sheet, drawn from the article's own attributes.

- **An original is drawn as it is alone,** dot for dot. Each sheet is laid out
  at the top of the page, fixed to a whole number of dots and then put under
  the one before.
- **Pages are counted here** when a fax is attached, and `pages` and `page` in
  the transmission are not used: one for the sender's sheet and one for each
  attached fax drawn. An original keeps its own count, which is itself and the
  faxes attached after it.
- **The name in the label** is the transmission's sender for the first
  attached fax and the `data-from` of the one before for the others. With no
  name there it says `FORWARDED`.
- **`p[data-fallback]`** directly in an attached `article` is not drawn. It is
  for a renderer older than this, which runs the articles together.
- **A self send** draws the attached sheets with no header over them. An
  original with `data-self` is drawn on `_bare.html`.
- If every `article` is empty, the sender's sheet is drawn.

Every sheet's element has the id `sheet`. A form's `#sheet[data-form="..."]`
rules select each of them, and `getElementById("sheet")` gives the first,
which is the only one when nothing is attached. The apps' fields scripts read
that one, so with a fax attached they report the cover and its height, not
the strip's. `window.facsimile.last.fits` has every sheet's lines; `qr` and
`tti` are the first drawn.

## The package

The apps draw with a copy of this folder: the one in their bundle, or a
newer one downloaded from the server
([server-cover-sheets plan](../../../docs/plans/2026-12-21-server-cover-sheets.md)).
`scripts/build-forms.mjs` writes `manifest.json`, which describes the
package:

| Key         | Meaning                                                                                                     |
| ----------- | ----------------------------------------------------------------------------------------------------------- |
| `version`   | The first 12 hex digits of the sha256 of the rest of the manifest                                           |
| `api`       | The native contract, `window.facsimile.version`                                                             |
| `root`      | Where `files` paths start, resolved against the manifest's URL                                              |
| `forms`     | The forms the pickers offer, in `forms.json` order: `id`, `label`, `re` and `checks` read from the template |
| `templates` | Every form id the package draws, offered or not                                                             |
| `files`     | Each file the page loads, by path under `root`, with `sha256-<hex>` of its bytes                            |

`files` holds the page, its scripts and its stylesheets. It holds no fonts:
the apps ship the font library (`../fonts`) and copy it beside a downloaded
package, so a form may use only fonts already in the library. A new font
needs an app build that adds it first.

The manifest is served at `/render/manifest.json` and at
`/render/api/<api>/manifest.json`, the path the apps ask for, both with
`Cache-Control: no-cache` (`site/_headers`). The apps ask for the highest
`api` they support.

The apps check the manifest at launch, on each return to the foreground and
in background refresh. A new `version` with a supported `api` is built in
`renderer/<version>/` (iOS: the app group container, so the share extension
reads it; Android: the app's files dir). A file whose hash matches one in the
bundle or the active package is copied from there; the rest are downloaded
and checked against `files`. One wrong hash discards the folder and keeps the
active package. A complete folder is made active, the previous one is kept,
and older ones are deleted. Debug builds take another manifest URL:
`FACSIMILE_RENDER_MANIFEST` on iOS, the `render_manifest` extra on Android.

A received fax whose `data-form` the active package does not draw triggers
one manifest check before it is drawn, for at most 8 seconds of the render's
20 on iOS and 10 of its 30 on Android. A package that is active by then
draws it; otherwise it draws plain, and the check finishes for the next fax.
The app logs the form id and both versions either way.

`api` goes up only when a package would break what the native side calls
(`render()`, `window.facsimile.last`, `pixelSize`, the fields script's DOM
reads, the message handler and the Android bridge) or needs native support a
form cannot carry. Before raising it, copy the current package's files and
manifest to `api/<old>/` with `root` set to `/render/api/<old>/`, so apps
that support only the old `api` keep a package. A form or renderer change
that keeps the contract needs no new `api`.

## Development

`demo.html` shows every sample in `samples.js` at 384, 576, 360 and 512 dots.
`index.html?sample=stamp&dots=576` renders one sample and sets
`data-rendered` on `<html>` when done.
