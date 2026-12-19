# Pixel fonts for small print type

Research for issue #9 (small type drops letters) and issue #71 (iOS drops strokes thinner than a dot). It covers the current type, candidate bitmap faces, the fonts fax software prints its header with, a trial of the Integer pipeline on Roboto Flex, a proposed type scale, and the rendering path. Nothing here changes the product. The decisions are Nicholas's and are listed at the end.

All images are in [`2026-12-19-pixel-fonts/`](2026-12-19-pixel-fonts/). Each panel is drawn at one image pixel per printer dot, cut to 1-bit, and enlarged by nearest neighbour to 1152 px wide, so a dot is 6 px at the 192 head, 3 px at 384 and 2 px at 576. The scripts that made them are in [`2026-12-19-pixel-fonts/scripts/`](2026-12-19-pixel-fonts/scripts/).

## Summary

- Vector type cut at 50% is the cause of both issues. A stroke prints only where it covers more than half a dot, and at the label size the strokes of Roboto Flex are near one dot wide.
- A pixel face removes the problem only when one font pixel is a whole number of dots. A single drawing enlarged by 1, 2 and 3 fits the 192, 384 and 576 heads and no others. A family with one drawing per size fits every head, including 360 and 512.
- Recommended: run the Integer pipeline on Roboto Flex and Roboto Mono and set every role below 26 dots in the result, at whole-dot font sizes. The trial here produced a working variable font in one run. It rendered identically to its source bitmaps in Chromium and in WebKit, including WebKit captured at 3 px per dot and reduced.
- The fallback with no new font work is Terminus (OFL) at 384 and above with a 5 by 8 face at 192. It is monospaced only, so labels and the TTI line change character.
- No font from a fax maker's firmware was found, and no open recreation of one. The two open fax header fonts found are GPL or LGPL and are drawn for a 1728-dot line.

## Outcome

Nicholas decided on 2026-12-19 to build the Roboto Flex trial out as Integer Roboto Flex and Integer Roboto Flex Compact in arfct/integer, with Regular, Medium and Bold at grids 7 to 26, and to set the renderer's small type in them. Terminus was applied first as an interim and then replaced. The roles that were Bold print in Regular until the Bold drawings are ready for print. The 192 head is a reference; sizes are chosen for 384 and 576.

## The current approach

- The unit is 1/192 of the sheet's width. The board is drawn at 384 dots, 2 dots per unit. Heads are 192 (1x), 384 (2x), 576 (3x), and also 360 (1.875x) and 512 (2.667x).
- All type is vector. Roboto Flex sets labels, notices and the fitted lines, whose width axis `tools/fit.py` solves. Roboto Mono sets values, table rows, the message and captions. Both are OFL 1.1 (`server/public/fonts/OFL-*.txt`).
- `server/public/render/base.css` sets `--d` to dots / 384 px. `server/public/forms/*.css` writes sizes as `calc(N * var(--d))`. The page is captured at one image pixel per dot and cut at luminance 128.
- `docs/design/cover-sheets.md` sets the rule: no live text below 10 board dots.

### Why it fails at small sizes

Sizes used in the samples, taken from `forms/*.css`: TTI 17, label and notice 10 (weight 700), value 15, table row 11, message 13, caption 10, all in board dots. Roboto's cap height is about 0.71 em.

| Role | Size at 384 | Cap at 192 | Cap at 384 | Cap at 576 |
|---|---|---|---|---|
| TTI line | 17 | 6 | 12 | 18 |
| Label, notice, caption | 10 | 3.5 | 7 | 10.5 |
| Table row | 11 | 4 | 8 | 12 |
| Message | 13 | 4.5 | 9 | 14 |
| Value | 15 | 5.5 | 11 | 16 |

Three things break it.

1. **Stroke width.** Roboto Mono 400 has a stem of 0.077 em: 0.85 dots at the 11-dot table row and 0.4 dots at the 192 head. Roboto Flex 400 is 0.085 em. A horizontal bar that is 0.8 dots tall and lies across two dot rows covers 40% of each and prints in neither. That is the E that loses its bars in issue #9.
2. **Capture scale.** Chromium snaps text to whole pixels at 1x. iOS WebKit draws at 3x and the renderer reduces it, so nothing is snapped and thin strokes are averaged away (issue #71).
3. **The 192 head.** A 10-dot label is 5 dots of em at 192 and its cap height is 3.5 dots. Latin capitals need 5 rows. No font fixes that; the size has to change.

[`01-current-vector.png`](2026-12-19-pixel-fonts/01-current-vector.png) shows the current faces in Chromium, in WebKit at 1 px per dot, and in WebKit at 3 px per dot reduced by a 3 by 3 box, each at 192, 384 and 576. In these captures:

- At 384 in Chromium every role reads. This agrees with the 10-dot rule.
- At 192 only the TTI line and the value read. The label line `TO FROM RE URGENT` comes out as marks, and the table rows and message are not legible.
- WebKit reduced from 3x is heavier and less even than Chromium at 384 and 576.

The WebKit captures are from Playwright's WebKit build on macOS. It is not iOS WebKit, and the 3 by 3 box is my stand-in for the renderer's reduction. Treat that row as an approximation of issue #71.

## How a pixel font meets the heads

A bitmap glyph is crisp only when one font pixel covers a whole number of dots. There are two ways to get that.

**A. One drawing, enlarged by whole multiples.** Draw on the 192-unit grid, one font pixel per unit. The enlargement is dots / 192.

| Head | dots / 192 | Result |
|---|---|---|
| 192 | 1 | exact |
| 384 | 2 | exact |
| 576 | 3 | exact |
| 360 | 1.875 | not whole. Use x1 (type 53% of design size) or x2 (107%, lines overflow) |
| 512 | 2.667 | not whole. Use x2 (75%) or x3 (112%, lines overflow) |

The cost is size. A 5-row capital is the smallest that reads, so the smallest cap height is 5 units: 10 dots at 384 against 7 today. Every small role grows by 43%, and the layout has to be redrawn for it. A drawing made on the 384 grid instead would need x0.5 at 192 and x1.5 at 576, which do not exist.

**B. One drawing per size, one font pixel per dot.** Keep the layout in units. At each head compute the role's size in dots, round it to a whole number, and use the drawing made for exactly that many rows.

| Role | Board size | 192 | 360 | 384 | 512 | 576 |
|---|---|---|---|---|---|---|
| Label, notice, caption | 10 | 5 → 7 | 9 | 10 | 13 | 15 |
| Table row | 11 | 5.5 → 7 | 10 | 11 | 15 | 16 |
| Message | 13 | 6.5 → 7 | 12 | 13 | 17 | 20 |
| Value | 15 | 7.5 → 8 | 14 | 15 | 20 | 22 |
| TTI line (fitted) | 17 | 8 | 15 | 17 | 22 | 22 or 26 |

Every head works, 360 and 512 included, because nothing is scaled. Sizes round by up to half a dot, so a line's width at 576 is not exactly 1.5 times its width at 384. The 192 head is the exception in both schemes: below 7 rows there is no drawing, so the small roles floor at 7 dots, which is 14 board dots and 40% over the design size.

Bitmap families with several strikes (Terminus, misc-fixed, Spleen) are scheme B with gaps. Their sizes are 12, 14, 16, 18, 20, 22, 24, 28, 32 and so on, so each role takes the nearest strike, not the exact size.

## Candidate faces

Measured from the font files with `scripts/measure.py`. "Cell" is advance by line height in font pixels. Latin-1 is the count of the 191 printable characters U+0020 to U+00FF present. All include the digits and `+ / : .`.

| Face | Licence | Source | Grid | Cap | Spacing | Weights | Latin-1 |
|---|---|---|---|---|---|---|---|
| Terminus 4.49.1 | OFL 1.1 | https://terminus-font.sourceforge.net/ | 6x12, 8x14, 8x16, 10x18, 10x20, 11x22, 12x24, 14x28, 16x32 | 8, 10, 10, 12, 13, 14, 15, 18, 20 | mono | regular, bold | 191 |
| X11 misc-fixed | public domain | https://www.cl.cam.ac.uk/~mgk25/ucs-fonts.html | 4x6, 5x7, 5x8, 6x9, 6x10, 6x12, 6x13, 7x13, 7x14, 8x13, 9x15, 9x18, 10x20 | 5, 6, 6, 6, 7, 7, 9, 9, 10, 9, 10, 10, 13 | mono | bold at 6x13, 7x13, 7x14, 8x13, 9x15, 9x18 | 191 |
| Spleen 2.3.0 | BSD 2-clause | https://github.com/fcambus/spleen | 5x8, 6x12, 8x16, 12x24, 16x32, 32x64 | 6, 8, 10, 15, 20, 40 | mono | one | 191 |
| Tom Thumb | MIT (as stated in the BDF) | https://robey.lag.net/2010/01/23/tiny-monospace-font.html | 4x6 | 5 | mono | one | 190 |
| Departure Mono 1.500 | OFL 1.1 | https://departuremono.com/ | 7x14 (11 px em) | 7 | mono | one | 191 |
| Tiny5 | OFL 1.1 | https://fonts.google.com/specimen/Tiny5 | 9 rows | 5 | proportional, digits 4 wide | one | not counted |
| Micro 5 | OFL 1.1 | https://fonts.google.com/specimen/Micro+5 | 11 rows | 5 | proportional | one | 179 |
| Silkscreen | OFL 1.1 | https://fonts.google.com/specimen/Silkscreen | 11 rows | 5 | proportional | regular, bold | 191, no lower case (small capitals) |
| Press Start 2P | OFL 1.1 | https://fonts.google.com/specimen/Press+Start+2P | 8x8 | 7 | mono | one | 191 |
| Jersey 10, Jersey 15 | OFL 1.1 | https://fonts.google.com/specimen/Jersey+10 | 19 and 27 rows | 10, 15 | proportional | one | 179 |
| Integer Sans | OFL 1.1 font, MIT build | https://github.com/arfct/integer | every grid 7 to 48 | 5 to 34 | proportional | light, regular, bold | 191 |
| Integer Flex, Integer Mono (trial, below) | OFL 1.1 as derivatives | scratch, not published | every grid 7 to 26 run | 5 to 18 | proportional and mono | light, regular, bold | 191 |

Licences for the Google Fonts faces are as listed on their pages. I read the licence files only for Terminus, Spleen, Departure Mono, misc-fixed and the two Roboto files.

Not suited: Press Start 2P is 8 wide for a 7-row capital, so the TTI line needs 456 dots. Silkscreen has no lower case. Jersey is a display face. Micro 5 and Jersey lack 12 Latin-1 characters each.

### How each maps to the heads

| Face | 192 | 384 | 576 | 360 and 512 |
|---|---|---|---|---|
| Integer Flex and Mono | grid 7 and 8, floor | exact grid per role | exact grid per role | exact grid per role |
| Terminus | no strike small enough (smallest cap is 8) | 12, 14, 18 | 16, 18, 20, 24 | nearest strike. At 512 the TTI line at 10 wide needs 570 of 490 dots and wraps |
| misc-fixed | 5x7 and 4x6 | 6x10, 6x13, 7x13, 9x15 | 9x15, 10x20, no strike between | nearest strike |
| Tiny5, Departure Mono, Spleen 5x8 (scheme A) | x1 | x2 | x3 | not whole. See `05` |

Renders, same lines and the same roles in each:

- [`02-integer-flex.png`](2026-12-19-pixel-fonts/02-integer-flex.png): Integer Flex and Integer Mono at 192, 384, 576, and Integer Sans (Inter) at 384 for reference.
- [`03-bitmap-strikes.png`](2026-12-19-pixel-fonts/03-bitmap-strikes.png): Terminus (Spleen 5x8 at 192) and misc-fixed (Tom Thumb for the TTI line at 192).
- [`04-unit-grid.png`](2026-12-19-pixel-fonts/04-unit-grid.png): scheme A. Tiny5 for labels, Departure Mono for the value, Spleen 5x8 for rows and message, at x1, x2, x3.
- [`05-heads-360-512.png`](2026-12-19-pixel-fonts/05-heads-360-512.png): the 360 and 512 heads for the current vector type, Integer, Terminus, and scheme A at the multiple below and above.
- [`07-label-urgent-zoom.png`](2026-12-19-pixel-fonts/07-label-urgent-zoom.png): the label line `TO FROM RE URGENT` from issue #9, every face, at 5 to 12 px per dot.

What the renders show:

- Every pixel face reads at every head it has a drawing for. None loses a bar, because no stroke is thinner than a dot.
- At 192 the TTI line (57 characters in 184 dots, 3.2 dots per character) fits on one line only in Integer Flex 8 at its narrowest width (181 dots). Tom Thumb needs 228, Tiny5 210, Spleen 5x8 285. Those wrap to two lines. The Integer Flex 8 line is tight and several digits touch.
- In scheme A the TTI line wraps at every head (420 of 368 dots at 384), because the smallest face is 43% larger than the current one.
- Terminus and misc-fixed are monospaced, so labels are wider and lighter than the bold Roboto Flex labels. Terminus 12 bold reads as a regular weight next to them.
- Integer Mono has two defects from the source. Roboto Mono's `l` comes out with a full-width top bar and reads as a capital I (`oIive oiI`). The slashed zero closes up at 7 to 11 rows and reads close to an 8. Both need hand overrides or a different source glyph.

## Fonts that fax machines print with

The request was for the TTI header and report fonts of Brother, Panasonic, Sharp, Canon, Ricoh and HP machines, and open recreations.

**No maker's font was found.** I searched for firmware font dumps, service-manual descriptions of the character generator, and recreations, for each of the six makers. The service manuals that the searches returned (Panasonic KX-FT series, Ricoh fax units, Brother FAX-4750) document settings and reports, and none of the passages I could read gives a font grid. I did not open the full PDFs, several of which are behind Scribd or ManualsLib. The fonts are firmware and I found no published copy.

**No open recreation of a fax maker's font was found.** The fonts that searches return under "fax" are display faces that imitate degraded output (Rubik Broken Fax, OFL; Apocalypse Fax and Old Fax, free on dafont and FontSpace with their own terms). They are outlines with damage drawn in, not bitmap faces, and are not candidates.

What can be said from standards and from machine manuals, without a font:

- A Group 3 line is 1728 dots across 215 mm (ITU-T T.4), about 204 dots per inch, at 98 lines per inch in standard mode and 196 in fine. This is from memory of T.4; the ITU pages turned up in search and I did not open them.
- The machine composes the TTI line itself and sends it as image rows at the top of each page. Some machines let the size be set: Konica Minolta has a "TTI Print Position and Character Size" setting (https://manuals.konicaminolta.eu/bizhub-4752-4052-UD/EN/contents/opkey_667_S.html). I read the page title and path only.

**Open fax software does carry header fonts.** These are the nearest thing to a real fax header face that can be read as data.

| Font | Where | Grid | Licence | Redistributable here |
|---|---|---|---|---|
| spandsp `header_font` | https://github.com/freeswitch/spandsp/blob/master/src/faxfont.h | 16 wide by 16 rows, cap 10, 256 characters. `t4_tx.c` repeats columns 1 to 4 times and rows 1 to 4 times by resolution | LGPL 2.1 | Only under LGPL terms. Not OFL, MIT or CC0 |
| efax `stdfont` | `efaxlib.c` in efax 0.9a (https://sources.debian.org/src/efax/) | 8 by 16, cap 9, 256 characters | GPL (efax is GPL; the file header states copyright 1995 Ed Casas) | Only under GPL terms |
| HylaFAX tag line font `lutRS18.pcf` | https://legacy.hylafax.org/content/Handbook:Advanced_Server_Configuration:Tagline(s) | Lucida Typewriter 18 point at 100 dpi, 15 wide | Bigelow & Holmes notice: use is free, the bitmaps may not be modified | No. Not rendered here |
| Dialogic fax boards | https://www.dialogic.com/~/media/manuals/docs/fax_api_win_v13.pdf (search snippet only) | Windows `OEM_FIXED_FONT`, 9 point for headers | proprietary | No |
| Thermal Sans Mono (receipt printers, not fax) | https://github.com/mike42/thermal-sans-mono | derived from GNU Unifont | GPL | Only under GPL terms |

[`06-fax-software-fonts.png`](2026-12-19-pixel-fonts/06-fax-software-fonts.png) renders the spandsp and efax fonts at one font pixel per dot. Both are drawn for a 1728-dot line. At 16 dots per character the spandsp font puts 34 characters across the 576 head, so the 57-character TTI line needs 912 dots: two lines there and three at 384. The efax font at 8 wide needs 456 dots: it fits on one line at 576 and takes two at 384 and three at 192. Its 9-row capital is close to the current message size at 384.

Neither is under a licence the brief accepts, and neither has more than one size. If the look of the efax font is wanted, Terminus 8x16 and Spleen 8x16 have the same cell and are OFL and BSD.

## Integer Flex: the Integer pipeline on Roboto Flex

`arfct/integer` renders a source variable font (Inter) onto whole-pixel grids 7 to 48 in three weights, and packs the drawings into one variable font with a stepped size axis and a stepped weight axis, so every instance is a real bitmap. I read `README.md`, `CLAUDE.md`, `docs/design.md`, `scripts/import-inter.py`, `build.py` and `check.py`.

### What was run

All on scratch copies in `~/.hermes/cache/scratch/integer-flex`. Nothing was written to the integer repo.

1. `scripts/prep.py` subsets `server/public/fonts/RobotoFlex.woff2` and `RobotoMono.woff2` to Integer's charset and renames the glyphs to the names the importer looks up (it uses Inter's glyph names).
2. `scripts/import-flex.patch` is the change to `import-inter.py`, 87 diff lines: the source path comes from the environment; `--wdth` and `--opsz` options fix those axes; every other Roboto Flex axis is pinned at its default; the weight ceiling is read from the font (1000 for Flex, 700 for Mono) in place of 900; the stem is measured on the left stem of `H` because Roboto Mono's `I` has serifs; the lower optical-size clamp is 8 in place of 14.
3. Import runs: Roboto Flex at wdth 100 on grids 7 to 26, three weights. Roboto Flex at opsz 30 and wdth 25, 38, 50, 62, 75, 100 on grids 8, 10, 12, 13, 15, 17, 20, 22, 26, regular and bold. Roboto Mono on grids 7 to 24.
4. `build.py --family "Integer Flex"` on the wdth 100 drawings, grids 7 to 24: 236 glyphs, 54 masters, 7 s, `IntegerFlex-VF.ttf` 1.96 MB, woff2 421 KB.
5. `check.py` on that font: every size and weight "exact" with 0 gray pixels, and 4 failures, all "crossbar missing: G" at 8 and 12 rows in light and regular.

Not run: grids 27 to 48; the Display family; `specimen.py`; any hand overrides; a build of the width variants or of Integer Mono into font files (their drawings exist as text sources and the renders here are drawn from those); Integer's own test of derived letters against Roboto's outlines beyond what the importer does by itself.

### What came out

- The pipeline runs on Roboto Flex with small changes. Regular stems are 1 px up to 18 rows and 2 px from 19. Bold stems are 2 px up to 15 rows and 3 px from 16.
- At 7 and 8 rows the bold is the heaviest instance smeared by one pixel, as in Integer Sans.
- [`07`](2026-12-19-pixel-fonts/07-label-urgent-zoom.png) puts Integer Flex 10 bold next to Integer Sans 10 bold and the vector label. The two Integer faces differ little at 10 rows: at one-pixel stems the grid decides most of the shape. The Roboto character shows from about 13 rows up.
- Roboto Mono needs the `l` and zero overrides noted above before it can set the message or the table rows.

### The built font in browsers

[`09-integer-flex-vf-in-browsers.png`](2026-12-19-pixel-fonts/09-integer-flex-vf-in-browsers.png). The scratch `IntegerFlex-VF.woff2` set as DOM text with `font-optical-sizing: auto` and `-webkit-font-smoothing: none`, captured, cut at 128 and compared pixel by pixel with the source bitmaps (`scripts/vf.mjs`).

| Engine | Capture | 7, 10, 10 bold, 15 bold, 20 px | 13 px | 10.5 and 12.75 px |
|---|---|---|---|---|
| Chromium | 1 px per dot | 0 pixels differ, 0 gray | 0 differ | wrong: over half the ink differs |
| WebKit | 1 px per dot | 0 differ, 0 gray | 0 differ | wrong |
| WebKit | 3 px per dot, box-reduced | 0 differ | 5 of 503 differ | wrong |
| Chromium | 3 px per dot, box-reduced | 0 differ | 0 differ | wrong |

So at whole-pixel font sizes the font is exact in both engines and survives the 3x capture, because every font pixel is a 3 by 3 block of device pixels and averages back to pure black or white. The 5 differing pixels in the 13 px row at 3x were not traced; the line's top was at a fractional position. A fractional font size picks the drawing below it and scales it, which breaks it. Font sizes must be whole dots.

### The width axis

Roboto Flex's width axis runs 25 to 151. Its range depends on optical size: at opsz 13 the TTI line measures 335 to 407 px across the whole axis, a 21% range, so narrow settings need a higher optical size. The CSS already sets the TTI line at opsz 30, and the width trials here use that.

Natural width of the TTI line in dots, regular weight, opsz 30:

| Grid | wdth 25 | 38 | 50 | 62 | 75 | 100 |
|---|---|---|---|---|---|---|
| 8 | 181 | 210 | 211 | 211 | 218 | 227 |
| 13 | 256 | 272 | 303 | 306 | 316 | 351 |
| 17 | 315 | 346 | 355 | 384 | 406 | 446 |
| 22 | 442 | 456 | 496 | 510 | 556 | 602 |
| 26 | 513 | 555 | 562 | 599 | 608 | 692 |

Advances are whole pixels, so width moves in jumps. A glyph that is 4.4 px wide at wdth 38 and 4.6 at wdth 50 is 4 and 5. Steps are uneven (grid 8 gives 210, 211, 211 for three settings) and there are far fewer distinct widths than settings.

Two ways to carry it:

- **Fixed width instances per grid.** Ship a small set of named widths, for example 25, 50, 75, 100, each a separate family or a third stepped axis value. This is what the trial did. It is simple and each drawing can be checked and overridden. Six widths times three weights times 42 grids is 756 drawings against Integer Sans's 126.
- **A stepped width axis.** Add `wdth` to the variable font as a third stepped axis with an `avar` map like the size axis. `build.py` has two axes and pads every glyph to the largest rectangle count across masters, so a third axis multiplies masters and file size. Six widths at the trial's size would be about 6 times 421 KB before any sharing. It also needs `build.py` and `check.py` changes that I did not attempt.

Only the fitted lines need width. Labels, notices and captions use wdth 100. So the practical split is one Integer Flex family at wdth 100 for all sizes, and a separate condensed set at opsz 30 limited to the grids the fitted lines use.

### Fitted lines at whole-pixel widths

Today `tools/fit.py` solves a continuous width so the line's natural width equals the room. With whole-pixel drawings the solve becomes a choice plus a remainder:

1. For the role's grid, take the widest width step whose natural width is at most the room.
2. Share the spare dots among the word spaces, whole dots each, left to right. If there are no spaces, share them among the letter gaps.
3. If no step fits, go down one grid and repeat.

[`08-fitted-line-width-steps.png`](2026-12-19-pixel-fonts/08-fitted-line-width-steps.png) shows every width step for the TTI line at grids 8, 17 and 22, the solved line, and the vector line below it.

| Head | Room | Solved | Spare dots, shared among 11 spaces |
|---|---|---|---|
| 192 | 184 | grid 8, wdth 25, 181 | 3 |
| 384 | 368 | grid 17, wdth 50, 355 | 13 |
| 576 | 552 | grid 26, wdth 25, 513 | 39 |
| 360 | 344 | grid 15, wdth 50, 318 | 26 |
| 512 | 490 | grid 22, wdth 38, 456 | 34 |

The solve is exact to the dot at every head, and the letterforms are never stretched. It is coarser than the vector solve: 39 spare dots at 576 is 3.5 extra dots per space, and at 576 the solver picked a narrow 26-row drawing where a 22-row drawing at wdth 62 (510) is the alternative. The rule for trading size against width needs a decision. The solve depends on the head, so `fit.py` would return a grid and width per head in place of one width.

### Work needed to ship it

- **Importer.** Move the patch into Integer as a second source: source path, axis pinning, weight ceiling, stem probe and the glyph-name mapping. 87 diff lines plus the 40-line prep script here.
- **Overrides.** Integer Sans carries hand overrides per grid. Integer Flex starts with none. Known: `G` crossbar at 8 and 12 rows (found by `check.py`); digits touching in the condensed grid 8. Each grid in use needs a read-through. For the type scale below that is about 12 grids in two weights.
- **Charset.** Integer's charset is 236 glyphs. Roboto Flex lacks three of them, U+20B1, U+20B7 and U+2117. The sheet needs Latin-1 and the punctuation of the TTI line, all present.
- **Roboto Mono.** Imports with the same patch. Its weight axis stops at 700, so bold is the 700 instance smeared at every grid up to 11. Needs overrides for `l` and zero at least. An alternative is to set the mono roles in Integer Flex with tabular digits, which Roboto Flex has, and drop the mono face from small sizes.
- **Width.** Decide between named width families and a stepped axis, then build the condensed set for the fitted-line grids.
- **`fit.py` and `render.js`.** The discrete solve above, and whole-dot font sizes per head.
- **Native.** iOS `SheetFont` and Android `res/font` load the same files, so they need the new font files and the same whole-dot sizing. Not examined.

## Hand-made bitmap faces

Scope: Nicholas asked for options beyond Terminus, in particular Geneva and Chicago. The 2x head (384) and 3x head (576) decide the ranking, and 360 and 512 were checked as well. The 1x head (192) is rendered as one reference row per face and was not used to rank. Every face below was downloaded, read from its own file, and rendered 1-bit with nearest-neighbour enlargement at 1 font pixel per dot. Each role takes the strike and whole multiple whose cap height is nearest the role's target: at 384 the targets are cap 8 for the status line, label, ID rows and caption, 11 for values and 10 for the message, scaled by head width over 384. Images are `10-handmade-<face>.png` (384, 576, 360, 512, then the 192 reference row), `10-handmade-compare-384.png`, `10-handmade-compare-576.png` and `10-handmade-compare-360-512.png`. The scripts are `scripts/mh.py` and `scripts/render10.py`; per-size numbers are in `scripts/handmade-catalog.json` and the chosen strike per role and head is in `scripts/handmade-roles.json`.

### Geneva and Chicago

- Apple's own Chicago and Geneva bitmaps are proprietary. No Apple file was used.
- ChiKareGo2 is a pixel-by-pixel copy of Chicago 12 by Giles Booth (BitFontMaker2 gallery, `https://www.pentacom.jp/pentacom/bitfontmaker2/gallery/?id=3780`). His post says letters and numbers are exactly faithful and punctuation is largely guesswork. The licence is the line "license : (Creative Commons Attribution)" on the gallery page. No licence file ships, no version is named, and the page does not say whether modification is allowed beyond what CC BY allows. It reproduces an Apple design, so redistribution rights also depend on Apple's claim, which I did not assess. Do not bundle it without a decision.
- FindersKeepers is Giles Booth's recreation of Geneva 9 (`...gallery/?id=3809`), same licence line. It has 125 of 191 Latin-1 codepoints. It is a recreation of the Mac Finder label face, not Geneva 12.
- Charcoal 12 by Rezmason on FontStruct has its download disabled: the page marks it "All Rights Reserved" while its licence field says Creative Commons BY-SA 3.0. Not downloaded. Geneva10Bold by Rezmason (FontStruct, listed as Open Font License) was not downloaded because FontStruct downloads need a login. No Geneva 12 recreation with a clear free licence was found.
- Monaco recreations: none found with a clear licence. ProFont (below) is the nearest in spirit and is MIT.
- The Amiga Topaz TrueType files in rewtnull/amigafonts are released under the GPL font exception, with Topaz itself marked as AmigaInc's copyright. Their outlines did not rasterize to a clean 1:1 pixel grid at 8 or 16 px, so they were not rendered.

### Faces rendered

Cap heights are in font pixels. Latin-1 counts are codepoints present of the 191 in U+0020 to U+007E and U+00A0 to U+00FF.

- Terminus 4.49.1, Dimitar Toshkov Zhekov. Licence: SIL Open Font License 1.1 (`OFL.TXT`, reserved name "Terminus Font"). Mono, regular and bold. Sizes 12, 14, 16, 18, 20, 22, 24 with caps 8, 10, 10, 12, 13, 14, 15. 191 of 191. 384 picks: status 12 (cap 8), label 12 bold, value and message 14 (cap 10). 576 picks: 18 (cap 12) for status and label, 24 (cap 15) for message, 12 at x2 (cap 16) for values. 360 uses the 384 picks. 512 uses 14 for status and label, 20 for message, 24 for values.
- Galmuri 2.40.4, Lee Minseo (quiple). Licence: SIL Open Font License 1.1 (`LICENSE.txt` in the release, which contains the OFL text). Proportional. Sizes 7, 9, 11, 14 with caps 7, 9, 11, 14, plus 11 Bold and 11 Condensed. 191 of 191 at every size. 384 picks: status 7, message 9, label 11 bold, value 11. 576 picks: status 11, message 14, label 11 bold, value 9 at x2 (cap 18). 512 picks: status 11, message and value 14. The only proportional face here with four sizes in one family, one of which is bold. Its shapes follow a Korean UI style, and its x-height is low against its cap (cap 9, x 6 at size 9).
- Pixel Operator, Jayvee Enaguas (HarvettFox96). Licence: Creative Commons Zero 1.0 (`LICENSE.txt`, "CC0 1.0 Universal"). Proportional, plus a mono variant. Sizes 8 and 16 with caps 7 and 9, regular and bold at both, 179 of 191. 384 picks: status 8, label 8 bold, message and value 16 (cap 9). 576 picks: 8 at x2 (cap 14) for status, label and message, 16 at x2 (cap 18) for values. 512: 16 for status and label, 8 at x2 for message. Only two strikes, so the choice at 576 is x2 or nothing.
- ChiKareGo2, Giles Booth. Licence as above. Proportional, one weight, one size, cap 9, x-height 7. 175 of 191. Heavy: at 384 it fills the line at a width of 8 dots for wide letters, so the sample TTI line wraps to two lines at 384 and the message to two. At 576 it is used at x1 (cap 9) for status and x2 (cap 18) for values and message. No bold, no smaller size.
- FindersKeepers, Giles Booth. Licence as above. Proportional, one weight, cap 7, x-height 5. 125 of 191. At 384 it fits the TTI line in one row. At 576 it is used at x2 (cap 14). In the 384 comparison image, I, l and 1 in `Il1` are hard to tell apart at 1 dot = 3 px; I did not zoom further.
- Cozette 1.30.0, Ines (the-moonwitch/Cozette). Licence: MIT (`LICENSE` in the release, "Copyright (c) 2020, Ines"). Mono, one size, 6x13 cell, cap 8, x-height 6. 191 of 191. Used at x1 for everything up to 512; at 576 and 512 it is used at x2 (cap 16) for values and message. No bold.
- Tamzen, Scott Fial (Tamsyn) and Suraj N. Kurapati. Licence: the file `LICENSE` reads "Tamsyn font is free. You are hereby granted permission to use, copy, modify, and distribute it as you see fit", with no licence name. Mono, regular and bold. Sizes 5x9, 6x12, 7x13, 7x14, 8x15, 8x16, 10x20 with caps 5, 7, 7, 8, 8, 9, 10. 175 of 191 (174 for regular 7x14, 8x15 and 8x16). 384 picks: status 7x14 (cap 8), label 7x14 bold, value and message 10x20 (cap 10). 576: 10x20 for status and label, 7x14 at x2 (cap 16) for values, 5x9 at x3 (cap 15) for message. 360 picks 6x12 for status. A real size ladder, so the nearest-strike rule works at all four heads.
- ProFont X11 build, Tobias Jung, Gareth Redman and others. Licence: MIT (`LICENSE`, "Copyright (c) 2014 Gareth Redman, Carl Osterwald, Stephen C. Gilardi, Andrew Welch"). Mono, regular only. Sizes 10, 11, 12, 15, 22, 29 with caps 6, 7, 8, 9, 14, 19. 191 of 191. The 17 px file reports an advance of 14, which looks wrong, so it was left out. 384 picks: status 12, message 15 (cap 9), values 10 at x2 (cap 12). 576: 10 at x2 (cap 12), message 22 (cap 14). 512: 22 for message and value.
- Gohufont, Hugo Chargois. Licence: WTFPL version 2 (`COPYING-LICENSE`). Mono, regular and bold. Sizes 11 and 14 with caps 8 and 9. 191 of 191. 384 picks: 11 for status, 11 bold for label, 14 for value and message. 576: 14 for status, 11 at x2 (cap 16) for message and values.
- Fairfax, Rebecca Bettencourt (Kreative Software, `open-relay/Fairfax`). Licence: SIL Open Font License 1.1 (`OFL.txt`; I did not check which reserved font names it lists). Mono, regular and bold, one size, 6x12 cell, cap 7, x-height 5. 191 of 191. Used at x1 at 384 and 360, at x2 (cap 14) at 576 and 512.
- Unifont 18.0.02 (reference only, not a candidate). Licence: SIL OFL 1.1 and GPLv2+ with the Font Embedding Exception. 16 px, cap 10, mono, 191 of 191. Not rendered.

### Which scales hit which roles

- 384 is 2x of the 192 unit. A strike drawn at x1 reaches cap 7 to 10, which covers the status line, label and message. Only Terminus, Tamzen and Galmuri have a strike for every role at 384 without a x2 jump. Single-size faces (ChiKareGo2, FindersKeepers, Cozette, Fairfax, and Pixel Operator within each size) hit one role well and the others by a x2 jump to cap 14 to 18, which is too big for values at 384.
- 576 is 3x. Strikes at x1 need cap 12 to 15, which only Terminus (18, 22, 24), Tamzen 10x20, ProFont 22 and Galmuri 11 and 14 supply. Faces with a small strike reach it at x2 (cap 14 to 18). A x3 jump only helps Tamzen 5x9 (cap 15).
- 360 and 512 are 1.875 and 2.667 times the unit, so no unit-grid multiple is whole. Strikes are chosen by cap height at 1 font pixel per dot with no fractional scaling,. 360 reuses the 384 picks for most faces. At 512 every face with a size ladder moves up one strike, and every single-size face goes to x2 or stays small.

### Ranking for 384 and 576, with 360 and 512 as a check

1. Terminus. OFL 1.1. Seven sizes in two weights and full Latin-1, so every role has a native strike at all four heads. It is mono, so it suits the status line best and cover text acceptably.
2. Galmuri. OFL 1.1. The best proportional choice: four sizes plus bold, full Latin-1, caps 7, 9, 11, 14 that match the cover roles at 384 and 576. Risk: Korean UI styling and a low x-height at size 9.
3. Pixel Operator. CC0. Proportional, regular and bold at caps 7 and 9, so labels and message work at 384. At 576 it is x2 only. The simplest licence of any face here.
4. Tamzen. Free licence with no name. Mono, regular and bold, the widest size ladder after Terminus. Latin-1 is 175 of 191.
5. ProFont. MIT. Mono, six sizes, but regular only, so labels have no bold.
6. Cozette. MIT. One size, cap 8, good at status and label size, no bold. Needs x2 for values.
7. Gohufont. WTFPL. Two sizes with bold, less range than ProFont.
8. ChiKareGo2. The Chicago look Nicholas asked for, but one size at cap 9, no bold, 175 of 191, wide letters that wrap the TTI line at 384, and an unclear licence on top of Apple's design.
9. Fairfax. OFL 1.1. One size, regular and bold. Good as a status face only.
10. FindersKeepers. The Geneva 9 look, but cap 7 only, 125 of 191, and the same licence issue as ChiKareGo2.

### Bundling

- Can be bundled with the licence text shipped alongside: Terminus, Galmuri, Fairfax (OFL 1.1), Pixel Operator (CC0, no condition), Cozette and ProFont (MIT, keep the copyright notice), Gohufont (WTFPL), Tamzen (permission text in its `LICENSE`, keep it). Converting an OFL face into the app's own glyph format is a modified version, and OFL forbids using a reserved font name for it. Use a different name.
- Not recommended without review: ChiKareGo2 and FindersKeepers. Credit to Giles Booth would be required under CC BY, the version is unstated, and they copy Apple designs.
- No font files were committed. The downloads are in `~/.hermes/cache/scratch/handmade-fonts`, and the sources are: Pixel Operator `https://www.dafont.com/pixel-operator.font`, Galmuri `https://github.com/quiple/galmuri` release v2.40.4, Cozette `https://github.com/the-moonwitch/Cozette` release v.1.30.0, Tamzen `https://github.com/sunaku/tamzen-font` (commit 3255e82), Gohufont `https://github.com/hchargois/gohufont` (commit cc36b8c), ProFont `https://tobiasjung.name/profont/` (X11 build), Fairfax `https://github.com/kreativekorp/open-relay` (commit 00c1567), Unifont `https://unifoundry.com/pub/unifont/unifont-18.0.02/`. `scripts/mh.py` expects them under `scripts/dl/hm/`.

## Proposed type scale

Sizes are in dots per head. "IF" is Integer Flex, "IM" is Integer Mono or Integer Flex with tabular digits. Every Integer size is one font pixel per dot.

| Role | Now | Face | 192 | 384 | 576 | 360 | 512 |
|---|---|---|---|---|---|---|---|
| TTI line | Flex 17, fitted | IF condensed, fitted | 8 | 17 | 22 or 26 | 15 | 22 |
| Label | Flex 700, 8 to 10 | IF bold | 7 regular | 10 | 15 | 9 | 13 |
| Cell label | Flex 700, 8 to 10 | IF bold | 7 regular | 10 | 15 | 9 | 13 |
| Notice | Flex 700, 10 | IF bold | 7 regular | 10 | 15 | 9 | 13 |
| Kicker | Flex, small | IF bold | 7 regular | 10 | 15 | 9 | 13 |
| Value | Mono 500, 15 | IM regular | 8 | 15 | 22 | 14 | 20 |
| Table row | Mono 11 | IM regular | 7 | 11 | 16 | 10 | 15 |
| Message | Mono 13 | IM regular | 7 | 13 | 20 | 12 | 17 |
| Footer caption | Mono 10 | IM regular | 7 | 10 | 15 | 9 | 13 |
| QR text | Mono, small | IM regular | 7 | 10 | 15 | 9 | 13 |
| Headers and mastheads up to 26 dots | Flex, fitted | IF condensed, fitted | grid per head | | | | |
| Large fitted lines, above 26 dots | Flex, fitted | stay vector Roboto Flex | | | | | |

Notes:

- At 192 the bold has 2-pixel stems in a 5-row capital and closes up, so labels use regular there and lose the weight contrast with values.
- At 192 everything small is 7 rows, which is 14 board dots where the design says 10. The 192 layout cannot be the 384 layout halved. Either the 192 head gets its own measures or the board's minimum rises to 14.
- At 360 the label is 9 rows, cap 6. It reads in [`05`](2026-12-19-pixel-fonts/05-heads-360-512.png).
- Large fitted lines stay vector. Above about 26 dots a Roboto Flex stem is 2 dots or more and the 50% cut does not drop it. Vector keeps the continuous width solve where it matters most. The kicker, cell label and QR text sizes are taken from the role names in the brief and the label size; I did not measure each in `forms/*.css`.

## Rendering path

Three ways to get exact pixels, in order of preference.

1. **Pixel-outline variable font as DOM text (Integer's model).** Font sizes are whole dots: `font-size: round(calc(N * var(--d)), 1px)` or a per-head table in `render.js`. Set `-webkit-font-smoothing: none`, `font-optical-sizing: auto`, no synthetic bold, `font-kerning: none`. Line tops and left edges must land on whole dots, so offsets need the same rounding that `base.css` already applies to box heights. Measured here: exact in Chromium and WebKit at 1x, and exact through a 3x capture with a 3 by 3 box reduction, apart from 5 pixels in one line that sat at a fractional offset. This fixes issue #71 without changing the capture, because every glyph edge is on a dot boundary and the box average returns 0 or 255. The text stays text: wrapping, selection and the allow-list of classes are unchanged.
2. **Bitmap atlas drawn to canvas.** `render.js` draws glyph bitmaps with `drawImage` and `imageSmoothingEnabled = false` at whole-dot positions, or writes pixels directly. Exact on every engine by construction and independent of font rasterisers. It works for Terminus and the other BDF faces without converting them to outlines. It replaces HTML text layout for those roles: wrapping, alignment and fitting move into JavaScript, and the message body, which is user HTML, is the hard case.
3. **Static pixel-outline TTF** (Tiny5, Departure Mono, or Terminus's TTF) at a whole multiple of its design size. Same CSS as 1. Exact only at whole multiples, so it serves scheme A.

For all three, the capture must stay at a whole number of device pixels per dot, and the reduction must be a box average over whole blocks. A capture at 2.67x or a bilinear reduction would bring gray back at the cut.

Not verified for any path: iOS WebKit itself, Android WebView, and whether iOS applies its own text smoothing at 3x that the macOS build does not.

## Recommendation and alternatives

**Recommended: Integer Flex and Integer Mono for every role up to 26 dots, as DOM text at whole-dot sizes; vector Roboto Flex above that.**

- It is the only option that is exact at all five heads without changing the layout's proportions at 360, 384, 512 and 576.
- It keeps Roboto's proportions, bold labels and a condensed fitted TTI line, so the sheet's character holds from 13 rows up.
- The pipeline exists and ran on Roboto Flex in one session. The font it built is exact in both engines, including through the 3x capture of issue #71.
- Cost: hand overrides on about 12 grids, the mono defects, a width decision, and changes to `fit.py`. It also ties Facsimile to the Integer repo's build.

**Alternative 1: Terminus at 384 and above, Spleen 5x8 or misc-fixed 5x7 at 192, drawn from an atlas or from Terminus's TTF.** No font work, OFL and BSD, hand-drawn and proven on screens. Monospaced only and no bold that reads as bold below 14 rows, so labels and the TTI line change character and the TTI line cannot be fitted by width. Sizes are the nearest strike. Good as an interim fix for issue #9 on the small roles.

**Alternative 2: scheme A with Tiny5 and Departure Mono.** Exact at 192, 384 and 576 with one small file each and the simplest CSS. The smallest cap is 10 dots at 384, so every small role grows 43%, the TTI line wraps at every head, and 360 and 512 have no whole multiple. It needs the board redrawn around larger small type.

**Alternative 3: keep vector type and raise the floor.** Set nothing below 13 or 14 board dots and fix the capture for iOS. No new fonts. It does not help the 192 head, where 14 board dots is a 5-dot cap with sub-dot stems, and it leaves the result dependent on each engine's rasteriser.

The trade between the recommendation and alternative 1 is work against character: Integer Flex keeps the design and costs font work; Terminus costs nothing and gives the small type a terminal look. They can be staged: Terminus-class strikes now for the roles under 13 dots, Integer Flex when its overrides are done.

## Decisions for Nicholas

1. Whether to build Integer Flex, and whether it lives in `arfct/integer` as a second source or in this repo.
2. Width: named width families (25, 50, 75, 100) or a stepped `wdth` axis in one file.
3. The mono roles: Integer Mono from Roboto Mono with overrides, or Integer Flex with tabular digits.
4. The 192 head: its own measures with a 7-row floor, or a board minimum of 14, or no support for small roles at 192. Also whether any shipping printer is 192 dots wide. I did not find one named in the docs I read.
5. The TTI line at 192: one tight line at 8 rows condensed, or two lines.
6. The fitting rule: prefer the larger grid at a narrower width, or the smaller grid at a wider width, and how much spare space per word gap is acceptable.
7. Where the vector boundary sits. 26 dots is a proposal from stem widths, not from a print.
8. Whether an interim Terminus fix for issue #9 is wanted before Integer Flex exists.

## Not verified

- Nothing was printed. Every claim about legibility is from 1-bit images on a screen. Thermal heads spread dots, and a 1-dot stem may print heavier or lighter than it looks here.
- iOS WebKit and Android WebView were not run. WebKit results are from Playwright's macOS build, and the 3x reduction is my 3 by 3 box average, not the app's code path.
- The current-type samples use a test page (`scripts/sample.html`) with the sizes from `forms/*.css`, not the product's forms. I also captured the product's own renderer for the standard, stamp and count forms at all five heads, but those captures are not in the images here.
- Issue #9's `URGLNI` did not reproduce at 384 in Chromium at the 10-dot label size. It reproduces in kind at 192 and matches the doc's report for 8 and 9 dot text.
- Integer Flex has no hand overrides and was not proofread glyph by glyph. Only the characters in the sample lines were looked at. `check.py` reports 4 failures.
- The width variants and Integer Mono were not built into font files, so their browser rendering is not tested. Only the wdth 100 family was.
- Fax makers' fonts: not found, as described. Fax line geometry is from memory of T.4. Licences of the Google Fonts faces, Tom Thumb and Thermal Sans Mono are as stated by their pages or files and were not checked further.
- Tiny5's Latin-1 coverage was not counted. The measuring script stopped on a later file.
- The native iOS (`SheetFont`) and Android font loading were not examined.
- Hand-made faces: nothing was printed. Latin-1 counts come from font cmaps, not from looking at each glyph. Licence texts were read from the files named above, but the ChiKareGo2 and FindersKeepers licence is only the one line on the gallery page, and whether those two files may be redistributed was not settled. Fairfax's and Galmuri's reserved font names were not checked. Strikes were picked by a cap-height rule, so a hand-picked size per role could beat the sheets. No Geneva 12, Charcoal or Monaco recreation could be fetched. Only the sample lines were inspected for glyph errors.
