# Terminus applied

Every form in `server/public/forms`, drawn through `server/public/render/index.html`
before (origin/main at 028b8fa) and after (branch `9-terminus`), 2026-12-19.

Each PNG is one form at one head: before on the left, after on the right, 1-bit,
enlarged 2 times (4 times at 192) by nearest neighbour. `index.html` shows them all.

- `chromium1-<dots>-<form>.png`: headless Chromium at device scale 1, thresholded at 128.
- `webkit3-ios-<dots>-<form>.png`: Playwright WebKit at device scale 3 with
  `-webkit-font-smoothing: auto` forced on every element, since iOS ignores
  `none`; then reduced 3 by 3 by the mean of each block and thresholded at 128,
  as `Threshold.bitmap` does on iOS (issue #71).

## Exactness

`scripts/check.py` compares every FxTerm character in a capture with its Terminus
bitmap drawn `k` dots to a pixel at the character's pen position. A character
is exact when every dot inside the glyph's bounding box matches and its pen
position is on a whole dot.

| Run | 360 | 384 | 512 | 576 | 192 |
|---|---|---|---|---|---|
| Chromium, scale 1 | 2860 of 2860 | 2860 of 2860 | 2860 of 2860 | 2860 of 2860 | 2302 of 2562 |
| WebKit, scale 1 | 2860 of 2860 | 2860 of 2860 | 2860 of 2860 | 2860 of 2860 | 2300 of 2562 |
| WebKit, scale 3, reduced | 2860 of 2860 | 2860 of 2860 | 2860 of 2860 | 2860 of 2860 | 2302 of 2562 |
| WebKit, scale 3, smoothing on, reduced | 2860 of 2860 | 2860 of 2860 | 2860 of 2860 | 2860 of 2860 | 2302 of 2562 |

At 192, 220 more characters fall outside the capture, clipped by their boxes.
192 is not a product head and was not tuned.

`URGENT`, `READ AND KEEP`, `NO REPLY NEEDED`, `END OF COVER`, `RE` and `PAGES`
are FxTerm in every run, so every stroke of them is in the count above.

## Scripts

- `scripts/render.mjs <public dir> <out dir>`: renders the samples per engine and head, and records each FxTerm character's position.
- `scripts/check.py <run dir> <terminus-font-4.49.1 dir>`: the exactness check, against the BDF sources.
- `scripts/compare.py <out dir> <dest dir>`: the before and after PNGs and `index.html`.
