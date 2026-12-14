# Cover sheet design system

The rules for anything Facsimile prints: the sheet, the type, the fitted lines,
the parts, and how to add a form. They are read off the twelve cover sheets on
the Figma board, written 2026-12-12.

- Board: [Facsimile: cover sheets](https://www.figma.com/design/NUdr43gEAytFsmX1Zc9atW), page "Cover sheets", frame `3:2`.
- Fitting tool: [`tools/fit.py`](../../tools/fit.py).
- Wording: [`wording.md`](wording.md).
- Product context: [issue #1](https://github.com/arfct/facsimile/issues/1), sections "Widths and resolutions" and "Cover pages and memoranda".

Nothing here has been printed. See [Not verified](#not-verified).

![The twelve sheets, thresholded to 1-bit at 384 dots](cover-sheets-board-1bit.png)

The picture is the board thresholded to black and white at 384 dots, which is
what a printer gets. [`cover-sheets-board.png`](cover-sheets-board.png) is
Figma's antialiased render of the same board.

## The medium

| Property | Value |
|---|---|
| Unit | The dot. Every measure in this document is in dots. One Figma pixel is one dot. |
| Width | 384 dots: 48mm at 8 dots/mm |
| Colour | Black or white. No grey, no opacity, no blur. |
| Length | The content's height. The cap for a whole fax is 2400 rows (issue #1). |

A design that needs grey uses a pattern of whole dots, as the resolution chart
and the hazard stripes do.

### Units and scale

The product's unit is 1/192 of the sheet's width, and a machine draws a form
at the scale its head allows (Nicholas, 2026-12-12; [issue #3](https://github.com/arfct/facsimile/issues/3)).

| Head | Scale | One unit |
|---|---|---|
| 384 dots | 2x | 2 dots |
| 576 dots | 3x | 3 dots |
| 512 dots | 2.67x | 2.67 dots |
| 360 dots | 1.875x | 1.875 dots |

**This document and the board are at 2x.** Every figure here is in dots on a
384-dot head, and `tools/fit.py` works in the same dots. Halve a figure to get
units: the live width of 368 is 184 units, and the message at 13 is 6.5.

The figures were not rewritten in units. The board's layer names and the
fitter's output record sizes in 384ths, and halving the document alone would
leave the three disagreeing.

A 1-dot rule is half a unit at 2x and a third of a unit at 3x. A rule's weight
is therefore given in the head's own dots, and a form draws a "1 dot" rule as
one dot at every scale. The 3-dot and 6-dot rules scale with the sheet.

## The sheet

- A sheet is a vertical stack 384 wide. Padding is 12 top, 8 left and right, 20 bottom.
- The live width is 368. Every full-width part is 368 wide.
- Nothing is positioned by hand. Space between parts is a gap from the scale below.
- A sheet opens with the TTI line and closes with the resolution chart and the footer caption. `04 Light` omits the chart; it is the only sheet that does.

Between those, the usual order is masthead, routing fields, check boxes,
message. A form may drop any of the four.

### Gaps

Use 4, 6, 8, 10, 12, 14 or 16. The smaller gaps hold a label to its value; the
larger ones set a fitted line or the chart apart.

| Gap | Count on the board |
|---|---|
| 12 | 24 |
| 8 | 22 |
| 10 | 16 |
| 14 | 13 |
| 16 | 11 |
| 6 | 6 |
| 4 | 5 |

The gap between the chart and its caption is 5, on every sheet. The board also
has gaps of 2, 19, 28 and 32, used once or twice each. Those are from before
this scale and are not to be copied.

### Rules

| Rule | Use | Count on the board |
|---|---|---|
| 1 dot | Under a field; between sections | 39 |
| 3 dots | Under a masthead; opening or closing a form | 9 |
| 6 dots | Above and below a name, once per sheet at most | 2 |
| Dashed, 2 dots high, 6 on and 4 off | A tear or section line on a poster form | `09` only |

Box strokes are 2 dots, drawn inside the box. The stamp's inner stroke is 6.

## Type

Two families, both from Google Fonts under the Open Font License:

- **Roboto Flex** for fitted lines, labels and notices. It is a variable font; the fitted lines depend on its width axis.
- **Roboto Mono** for anything a machine would have filled in: values, table rows, the message, the footer caption.

All text is upper case except the message.

| Role | Face | Size | Tracking | Use |
|---|---|---|---|---|
| Fitted line | Roboto Flex, any weight | Solved | Solved | Mastheads, names, slogans, the TTI line |
| Label | Roboto Flex Bold | 9 | 8% | `TO`, `FROM`, `DATE`, `RE`, `MESSAGE` |
| Cell label | Roboto Flex Bold | 8 | 10% | Labels stacked above a value (`02`, `08`) |
| Check label | Roboto Flex Medium | 10 | 4% | Beside a check box |
| Kicker | Roboto Flex Bold or Black | 10 to 12 | 20% to 60% | `A FAX FOR`, `ATTN`, `FAX FOR` |
| Notice | Roboto Flex Bold | 9 | 6% | One line of instruction under the fields |
| Value | Roboto Mono Medium | 15 | 0 | Beside a label |
| Cell value | Roboto Mono Medium | 14 | 0 | Under a cell label |
| Table row | Roboto Mono Regular, value in Bold | 11 | 0 | Key on the left, value on the right |
| Message | Roboto Mono Regular | 13 on 20 | 0 | The sender's text, sentence case |
| Footer caption | Roboto Mono Regular | 8 | 0 | Centred under the chart |

`04 Light` sets its labels, values and message in Roboto Flex Light and Regular
at 12 and 16. It is the one sheet with no Roboto Mono outside the caption, and
the departure is the form.

### Smallest size

**Set no live text below 10.** Thresholded to 1-bit at 384 dots, the board's
8 and 9 text loses letterforms: the footer caption reads `CND OF COVCR`, the
label `RE` reads `RC`, and `PAGES` reads `PAGCS`. The check labels at 10 and
everything at 11 and above read correctly.

The board predates this rule. Its label, cell label, notice and footer caption
roles are at 8 and 9 and need to move to 10. Labels at 10 have not been drawn,
so the widths of the label column are not known yet.

The test was a threshold at 50% of Figma's antialiased export. The product's
renderer may draw small type better than that, by hinting or by drawing at the
printer's own dot count. Until it is shown to, 10 is the floor. On a 576-dot
head the same layout is drawn at 3x where this document is 2x, so a 10 there
is 15 dots.

## Fitted lines

A fitted line is one line of Roboto Flex whose ink runs exactly from the left
edge of its box to the right. The system's large type is all fitted lines.

### A fitted line is solved, not scaled

A line is never stretched as a picture. The fitter changes the font's width
axis until the line's ink is the target width, in this order:

1. At the starting size and the chosen weight, find the width-axis value (`wdth`, 25 to 151) that sets the ink to the target. This is a bisection on the shaped line, with kerning on.
2. If the line is too wide at the narrowest allowed `wdth`, step the size down by 1 and solve again.
3. If the line is too narrow at the widest allowed `wdth`, and the line may grow, step the size up by 1 and solve again, up to the line's largest size.
4. If it is still too narrow, add the same space between every pair of letters until it fits.

The ink is measured from the first glyph's left edge to the last glyph's right
edge, so side bearings don't inset the line.

`tools/fit.py` does this and writes the outline as an SVG, which is how the
lines reach Figma:

```
tools/fit.py MIKE --width 320 --wght 1000 --max-wdth 90 --grow 220 \
    --font RobotoFlex.ttf -o mike.svg
```

It prints the settings it arrived at:

```
MIKE / fit wght 1000 wdth 88.7 opsz 144 size 127
```

### Settings

| Setting | Rule |
|---|---|
| Target width | 368. Inside a band with 12 padding: 344. Inside the stamp: 320. |
| Weight (`wght`) | Chosen per line, 100 to 1000. The board uses 200 to 1000. |
| Width (`wdth`) | Solved, 25 to 151. A line may narrow its range; see the stretch cap. |
| Optical size (`opsz`) | 144 at size 30 and above; 60 at 22 to 24; 30 at 18 and below |
| Size | A name starts at 96. On the board, `FAX` and `01/03` are at 150, slogans at 18 to 39, and the TTI line at 17. |
| Height | `round(size × 0.712) + 2`: the cap height plus 1 dot above and below |

Fitted lines are upper case and figures only. The height rule has no room for
a descender.

### Stretch cap

A heavy name isn't stretched past `wdth` 90. `MIKE` at weight 1000 solved to
141.7 at size 96 and was rejected as too wide (Nicholas, 2026-12-12). Capped at
90, it grows to size 127 and solves to 88.7, filling the same 320.

Two short names are still at the wide end: `INES` (800, 150.3) and `JOSH`
(200, 150.3). Whether the cap applies to every name, or only above some weight,
is not decided.

### Range tested

| Line | Letters | Weight | Solved `wdth` | Size |
|---|---|---|---|---|
| `BARTHOLOMEW` | 11 | 800 | 26.1 | 81 |
| `ALASTAIR` | 8 | 900 | 56.4 | 96 |
| `NICHOLAS` | 8 | 700 | 80.0 | 96 |
| `JONATHAN` | 8 | 400 | 94.3 | 96 |
| `MIKE` | 4 | 1000 | 88.7 | 127 |
| `INES` | 4 | 800 | 150.3 | 122 |
| `JOSH` | 4 | 200 | 150.3 | 124 |

`BARTHOLOMEW` is 1.1 above the axis floor of 25 and has already stepped down
from 96 to 81. A longer name at that weight gets smaller, not narrower. Names
of fewer than 4 or more than 11 letters have not been set.

### In Figma

Figma text can't hold a solved `wdth` to a tenth, so a fitted line is an
outline, not live text. Its layer name carries the settings that made it:

```
<TEXT> / fit wght <n> wdth <n> opsz <n> size <n> [track <n>]
```

To change a fitted line, run the tool with new text or settings and replace
the outline. Don't scale it and don't edit its points. The name is the only
record of how it was made, so it is updated with the outline.

## Parts

Every sheet is built from these. Layer names on the board match the names here.

| Part | Build |
|---|---|
| **TTI line** | The header a fax machine prints on each page: `12 DEC 2026 09:14   FROM: MARGOT  +1 510 555 0188   P.01/03`. A fitted line at size 17, weight 560, `opsz` 30, 368 wide and 14 high. First on every sheet. |
| **Masthead** | One to three fitted lines. A sheet has one. |
| **Band** | A black block with 12 padding holding white text or a white fitted line (`02`, `07`, `11`). |
| **Field** | A label and a value on one baseline, 9 above and 3 below, then a 1-dot rule. |
| **Cell grid** | A 2-dot box divided by 1-dot lines, each cell a cell label over a cell value (`02`). |
| **Pair** | A cell label over a cell value with no box (`08`). |
| **Table row** | A key on the left and a value on the right (`06`, `09`). |
| **Check box** | An 11-dot square with a 2-dot stroke and a check label 5 to its right. On is solid black. No tick is drawn. Two to a row. |
| **Stamp** | A 2-dot box with 4 padding around a 6-dot box with 12 padding around one fitted line (`10`). Strokes take layout space, so the line's target is 368 less both strokes and both paddings on each side: 320. |
| **Pages box** | A 2-dot box holding `PAGE` and a fitted `1/3`, 120 wide (`08`). |
| **Route row** | A 13-dot check box with a name in Roboto Mono 13, and `INITIAL ______` on the right. The addressee's row is on, in Bold, and reads `YOU ARE HERE` (`11`). |
| **Hazard stripes** | 368 by 20, diagonal bars. Above and below a masthead (`03`). |
| **Message** | The sender's text in the message style, full width. |
| **Resolution chart** | 368 by 28: groups of vertical bars 8, 6, 4, 3, 2 and 1 dots wide. It shows on paper what the head resolved. Last but one on every sheet. |
| **Footer caption** | `END OF COVER  /  PAGE 01 OF 03`, centred, 5 under the chart. |
| **Sender's link** | The sender's link as a QR code, centred, with the link as text directly under it. Printed only when the reply check box is on (`01`, `10`). See [The sender's link](#the-senders-link). |

## Forms

One sheet is one form. The number is its place on the board.

| Sheet | Form | Masthead | What sets it apart |
|---|---|---|---|
| `01 Standard` | Office cover sheet | `FAX` at 900, `TRANSMITTAL COVER SHEET` | Six fields, four check boxes, a notice |
| `02 Banner and grid` | Ruled form | `FACSIMILE TRANSMISSION`, white on a band | Cell grid in place of fields |
| `03 Urgent` | Warning | `URGENT` at 1000 between hazard stripes | A reply deadline row |
| `04 Light` | Letterhead | `FACSIMILE` at 200, `MARGOT` at 300 | The sender is the masthead. No Roboto Mono. |
| `05 Addressed` | Addressed | `A FAX FOR`, `NICHOLAS` at 700, `FROM MARGOT` | The recipient is the masthead |
| `06 Page count` | Transmission report | `01/03` at 900 | The count is the masthead; a table of machine rows |
| `07 Inverse block` | Addressed | `INES` at 800, white on a band | Sender and page count inside the band |
| `08 Attention slip` | Addressed | `BARTHOLOMEW` at 800 between 6-dot rules | Pairs on the left, pages box on the right |
| `09 Three-line poster` | Addressed | `ATTENTION` 300, `ALASTAIR` 900, `3 PAGES FOLLOW` 500 | Three weights, dashed rules |
| `10 Stamp` | Addressed | `MIKE` at 1000 in a stamp | Read-and-reply check boxes |
| `11 Routing slip` | Circulation | `ROUTING SLIP` on a band, `JONATHAN` at 400 | A route row for each of six names |
| `12 While you were out` | Phone message | `WHILE YOU WERE OUT`, `JOSH` at 200, `MARGOT SENT A FAX` | Message-pad check boxes |

### In the renderer

The renderer (`server/public/forms/`, [README](../../server/public/render/README.md#forms))
has all twelve sheets, keyed by the payload's `data-form`: `standard`,
`banner`, `urgent`, `light`, `addressed`, `count`, `inverse`, `attention`,
`poster`, `stamp`, `routing`, `phone`. A payload carries the recipient, the
sender, the date, the page count, `RE` (its `h1`), the message and check box
names, so where a sheet shows more, the form maps it to those or drops it:

| Form | Mapped | Dropped or changed |
|---|---|---|
| `banner` | Cells TO/FAX, FROM/FAX, DATE/TIME, PAGES/REF, RE, COMMENTS. Check boxes `urgent`, `reply`, `review`, `comment` | Cell labels at 10, not 8 |
| `urgent` | TO, FROM, PAGES, RE. The reply row is check box `reply`, REPLY REQUESTED | The deadline (`BY 18:00 TODAY`): a payload has none |
| `light` | The sender is the fitted name. TO, DATE, PAGES, RE | PAGES prints two digits (`03`), not `3`. Kicker at 10, not 9 |
| `count` | `{page}/{pages}`, PAGE ONE OF THREE in words, the report head's number is `{ref}`. Rows REMOTE MACHINE (recipient), FAX NO., SENDER, START, PAGES | DURATION, MODE and RESULT. REMOTE STATION reads REMOTE MACHINE (wording.md) |
| `inverse` | The recipient in the band; FROM and the page count on the band's last line; DATE, RE | |
| `attention` | The recipient between the 6-dot rules; FROM, DATE, RE pairs; the pages box is `{page}/{pages}` without zeros | Cell labels at 10, not 8 |
| `poster` | The recipient as the middle line; `3 PAGES FOLLOW` from the page count (`1 PAGE FOLLOW` for one); FROM, DATE, RE rows | |
| `routing` | The recipient as the fitted name and as the first route row (on, YOU ARE HERE); FROM and the page count in the notice | The other five names: their rows print a line to write a name on, and INITIAL ______. The addressee's row is first, not fourth |
| `phone` | The recipient after TO; `<SENDER> SENT A FAX`; DATE and TIME. Check boxes `faxed`, `reply` (PLEASE FAX BACK), `again`, `urgent` | |


### The sender's link

A sheet whose sender ticks the reply check box (`reply`: `PLEASE REPLY` on
`01` and `02`, `REPLY REQUESTED` on `03`, `READ AND REPLY` on `10`,
`PLEASE FAX BACK` on `12`) prints the sender's link, so the recipient can
fax back from a phone. The link and its rules are in
[the deep-links plan](../plans/2026-12-12-deep-links.md#the-format):

```
HTTPS://FACSIMILE.FYI/TO/7K3M9QXA2F/MARGOT
```

The renderer builds it from the transmission's `from.handle` and `from.name`.
With no handle, or with the box off, the part and its gap are left out and the
sheet is as before. Other forms print no link.

| Property | Rule |
|---|---|
| Code | QR, error correction level M, the smallest version that holds the link. Alphanumeric mode when the link is all upper case, digits and `%`, which a percent-encoded name always is unless it has characters outside A to Z. |
| Module | 6 dots at 2x (3 units). At other heads, the nearest whole number of device dots to 3 units, never less than 1: 9 at 576, 8 at 512, 6 at 360. |
| Quiet zone | 4 modules of white on every side, drawn as part of the code. It is the space around the code; no gap is added inside it. |
| Size | Version 3 holds a link of up to 61 alphanumeric characters (an encoded name of up to 25) and is 29 modules: 174 dots, 222 with the quiet zone. Version 4 holds 90 (any 32-letter name) and is 33 modules: 198 dots, 246 with the quiet zone. |
| Colour | Black modules on white, drawn in device dots with no smoothing. |
| Text line | The link, Roboto Mono Bold 10, line height 12, centred, directly under the quiet zone. |
| Wrapping | One line when it fits: 61 characters at 10. A longer link breaks after the handle's `/`, so the name starts the second line. A name too long for its own line breaks anywhere. |

The text line is at the footer caption's size, raised to 10 by the
[smallest-size rule](#smallest-size), and set in Bold where the caption is
Regular. At Regular, thresholded at 384 dots, `H` reads `II`, `T` loses its
bar and `E` reads `L`. At Bold every character of the sample link reads. A
person types this line, so it is set to be read, not to match the caption.

Placement, with gaps from the scale:

- **`01 Standard`:** after the notice and its gap of 12, then a gap of 16 before the chart.
- **`10 Stamp`:** after the message and its gap of 16, then a gap of 16 before the chart.

The code and the text sit between the sheet's last written content and the
resolution chart, which keeps the chart and the caption last on the sheet.

### Adding a form

1. Start from a paper form that exists: a slip, a ticket, a report, a label. Issue #1 lists candidates (telegram, IOU, raffle ticket, prescription).
2. Decide what the masthead says: the form's title, the recipient, the sender or a count. That choice is most of the form.
3. Build it from the parts above. A new part is justified by the paper form having it, and is added to the Parts table.
4. Fit the masthead lines with the tool. Put the settings in the layer names.
5. Name the frame `<nn> <Form>` or `<nn> <Form> / <NAME>` and place it last on the board.
6. Threshold the frame to 1-bit and read every line before calling it done.

**Don't add a name by cloning a sheet.** A new name on the board gets a form
the board doesn't have yet (Nicholas, 2026-12-12). Two sheets that differ only
in the name show nothing the fitter doesn't already guarantee.

In the product the reverse holds: a form takes any recipient's name, and only
the fitted line is solved again.

### Wording

What the sheets say, the formats of dates, counts and numbers, how long a
line can be, and how to word a new form are in [`wording.md`](wording.md).

## Not verified

- **Nothing has been printed.** Every claim about legibility comes from thresholding Figma's export, not from paper.
- **The smallest-size rule is from one test**, described under [Smallest size](#smallest-size). The board has not been redrawn to meet it.
- **The TTI line with a long machine name.** With `MARGOT AND BARTHOLOMEW` as the sender, the fitter lands on size 12 at `wdth` 42.9, where the line was designed at 17 and the smallest-size rule asks for 10 on live text. The machine name needs a length limit, or the line needs a second layout. Neither is decided.
- **Other scales.** No sheet has been drawn at 3x for a 576-dot head, or at the two scales that aren't whole numbers. Whether the 3-dot and 6-dot rules should scale or stay fixed is a guess until one is.
- **The product's renderer.** The board is drawn in Figma. In the product the receiving machine draws the form in a browser or web view (issue #3). Whether a browser's text measurement solves a fitted line to the same `wdth` as `tools/fit.py`, and whether Safari and Chrome threshold to the same dots, is not tested.
- **`tools/fit.py`** reproduces the board's settings for `MIKE`, `NICHOLAS`, `BARTHOLOMEW`, `A FAX FOR` and the TTI line. The other lines were not re-run after the tool was tidied for the repo.
- **Photos and dithering** are not covered. No sheet has an image.
- **The sender's link on paper.** The QR code decodes from the renderer's 1-bit capture at 360, 384, 512 and 576 dots (jsQR, 2026-12-12). It has not been printed or scanned with a phone camera. The text line's `S` and `5` are close at 1-bit; a handle can hold both.
- **The sender's link on the board.** The part is in the renderer and in this document, not yet on the Figma board.
