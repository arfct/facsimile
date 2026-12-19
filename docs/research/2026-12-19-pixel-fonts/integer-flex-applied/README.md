# Integer Flex applied to the renderer

Branch `9-integer-flex`, from `9-terminus`. Small type is set in Integer Flex
and Integer Flex Compact (arfct/integer, branch `integer-flex`, commit
`54116b4`). Open `index.html`.

Each image has three columns: `origin/main` (Roboto Flex and Roboto Mono),
`9-terminus` (FxTerm) and `9-integer-flex`. Every form at 384, 576, 360 and
512 dots, and 192 for reference. 1-bit, enlarged 2 times (4 at 192) by nearest
neighbour.

- `chromium1-<dots>-<form>.png`: Playwright Chromium at device scale 1.
- `webkit3-ios-<dots>-<form>.png`: Playwright WebKit at device scale 3 with
  `-webkit-font-smoothing: auto` forced on every element, since iOS ignores
  `none`, reduced 3 by 3 and thresholded at half as `Threshold.bitmap` does on
  iOS (issue #71).

## Sizes used, in dots

| Role | Face | 360 | 384 | 512 | 576 | 192 |
|---|---|---|---|---|---|---|
| TTI line | Compact Regular | 15 | 17 | 22 | 25 | 7, stepped down from 8 |
| Value, cell value | Medium | 14 | 15 | 20 | 22 | 7 |
| Message | Regular | 12 | 13 | 17 | 20 | 7 |
| Table row | Regular, value Bold | 10 | 11 | 14 | 16 | 7 |
| Label, cell label, check label, kicker, notice, caption, link text | Bold | 9 | 10 | 13 | 15 | 7 |

The TTI sample line fits at its full size on every form at 360, 384, 512 and
576 with three-space gaps. At 192 it is 7 with two-space gaps and no name.

## Exactness

`scripts/check.py` compares every Integer Flex character on every form with
its source bitmap (`glyphs/flex/<grid>/<weight>.txt` and
`glyphs/flex-compact/...` in the integer worktree). A character is placed at
the dot the browser reports or one dot either side, whichever matches best,
then compared strictly. Results are in `check/`.

| Run | 360 | 384 | 512 | 576 | 192 |
|---|---|---|---|---|---|
| Chromium, scale 1 | 2855 of 2855 | 2855 of 2855 | 2855 of 2855 | 2855 of 2855 | 2771 of 2773 |
| WebKit, scale 1 | 2855 of 2855 | 2855 of 2855 | 2855 of 2855 | 2855 of 2855 | 2771 of 2773 |
| WebKit, scale 3, smoothing off, reduced | 2855 of 2855 | 2855 of 2855 | 2855 of 2855 | 2855 of 2855 | 2771 of 2773 |
| WebKit, scale 3, smoothing on, reduced | 2855 of 2855 | 2366 of 2855 | 2216 of 2855 | 2408 of 2855 | 2716 of 2773 |

Five characters per head have no glyph in the files and are skipped.

With smoothing on, the characters that miss are at sizes where a dot is not a
whole number of font units (unitsPerEm 5040): Compact Regular 17 (481 at 384),
22 (416 at 512) and 25 (247 at 576); Flex Regular 17 (215 at 512); Medium 22
(194 at 576); Bold 11, 13 and 22 (8, 8 and 6). Their outlines fall between
dots, so antialiasing greys an edge that thresholds either way. Sizes 9, 10,
12, 14, 15, 16 and 20 are exact. This is a font fix (outline points on whole
dots at every size) in arfct/integer, not a renderer fix.

## Reproduce

    node scripts/render.mjs <server/public> <out>/flex
    python scripts/check.py <out>/flex/<run> <integer worktree>
    python scripts/compare.py <out> .

with `<out>/main` and `<out>/terminus` rendered the same way from
`origin/main` and `origin/9-terminus`.
