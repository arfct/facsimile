#!/usr/bin/env python3
"""Cut fixture faxes for the app out of the design board.

    python3 ios/scripts/make-fixtures.py   (needs Pillow)

docs/design/cover-sheets-board-1bit.png holds twelve 384-dot cover sheets on a
432-pixel pitch. This crops four of them, with the paper margin above and
below, into ios/Facsimile/Fixtures/fixture-N.png: 384 pixels wide, black and
white only. FACSIMILE_FIXTURES=1 loads them into the roll in debug builds.
"""

import os

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))
BOARD = os.path.join(ROOT, "docs", "design", "cover-sheets-board-1bit.png")
OUT = os.path.join(ROOT, "ios", "Facsimile", "Fixtures")

# (column, row band) on the board; a band is the y range of one row of sheets.
BANDS = [(40, 740), (770, 1330), (1360, 1900)]
PICKS = [(0, 0), (1, 0), (2, 0), (2, 1)]
PAD = 24


def main():
    board = Image.open(BOARD).convert("L")
    os.makedirs(OUT, exist_ok=True)
    for n, (col, row) in enumerate(PICKS, start=1):
        x0 = 48 + 432 * col
        y0, y1 = BANDS[row]
        band = board.crop((x0, y0, x0 + 384, y1))
        px = band.load()
        ink = [y for y in range(band.height) if any(px[x, y] < 128 for x in range(band.width))]
        top, bottom = max(0, ink[0] - PAD), min(band.height, ink[-1] + 1 + PAD)
        sheet = band.crop((0, top, 384, bottom)).point(lambda v: 255 if v >= 128 else 0)
        path = os.path.join(OUT, f"fixture-{n}.png")
        sheet.save(path, optimize=True)
        print(path, sheet.size)


if __name__ == "__main__":
    main()
