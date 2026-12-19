#!/usr/bin/env python3
"""Build the renderer's pixel faces from Terminus Font's BDF strikes.

Each BDF strike becomes one woff2 whose outlines are the strike's pixels as
squares, so a browser draws the bitmap exactly when the font size is the
strike's pixel height times a whole number and the text sits on whole dots
(docs/design/cover-sheets.md, "Pixel type"). One em is the strike's height:
at font-size h * k px one font pixel is k CSS pixels.

Terminus Font 4.49.1 is by Dimitar Toshkov Zhekov under the SIL Open Font
License 1.1 with the Reserved Font Name "Terminus Font". These files are a
modified version (outlines made from the bitmaps), so they are named FxTerm,
not Terminus. Source: https://terminus-font.sourceforge.net/
(terminus-font-4.49.1.tar.gz, SHA-256
d961c1b781627bf417f9b340693d64fc219e0113ad3a3af1a3424c7aa373ef79).

Needs fontTools and brotli.

    tools/terminus-webfont.py path/to/terminus-font-4.49.1 server/public/fonts \
        --ttf android/app/src/main/res/font

--ttf also writes each face as TTF (fxterm_14.ttf, fxterm_14_bold.ttf) for
Android, whose font resources cannot be woff2.
"""
import argparse
import os
import sys

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

SIZES = [12, 14, 18, 20, 24]
WEIGHTS = {"n": ("Regular", 400), "b": ("Bold", 700)}
UNIT = 16  # font units per pixel; integers keep every edge on a pixel line


def read_bdf(path):
    glyphs: dict = {}
    props: dict = {}
    with open(path, encoding="latin-1") as f:
        lines = iter(f.read().splitlines())
    for line in lines:
        key, _, rest = line.partition(" ")
        if key in ("FONT_ASCENT", "FONT_DESCENT"):
            props[key] = int(rest)
        elif key == "FONTBOUNDINGBOX":
            props["bbx"] = [int(v) for v in rest.split()]
        elif key == "STARTCHAR":
            g: dict = {"name": rest}
            for line in lines:
                key, _, rest = line.partition(" ")
                if key == "ENCODING":
                    g["code"] = int(rest)
                elif key == "DWIDTH":
                    g["adv"] = int(rest.split()[0])
                elif key == "BBX":
                    g["bbx"] = [int(v) for v in rest.split()]
                elif key == "BITMAP":
                    rows = []
                    for line in lines:
                        if line == "ENDCHAR":
                            break
                        rows.append(int(line, 16))
                    g["rows"] = rows
                    break
            if g.get("code", -1) >= 0:
                glyphs[g["code"]] = g
    return props, glyphs


def rects(g):
    """Horizontal runs of set pixels, merged down while the run repeats, as
    (x, y_top, w, h) in pixels with y counted up from the baseline."""
    w, h, xo, yo = g["bbx"]
    nbits = ((w + 7) // 8) * 8
    runs = []
    for r, bits in enumerate(g["rows"]):
        x = 0
        row = []
        while x < w:
            if bits >> (nbits - 1 - x) & 1:
                s = x
                while x < w and bits >> (nbits - 1 - x) & 1:
                    x += 1
                row.append((s, x))
            else:
                x += 1
        runs.append(row)
    out = []
    open_ = {}
    for r, row in enumerate(runs):
        nxt = {}
        for run in row:
            if run in open_:
                nxt[run] = open_[run]
            else:
                nxt[run] = r
        for run, start in open_.items():
            if run not in nxt:
                out.append((run, start, r))
        open_ = nxt
    for run, start in open_.items():
        out.append((run, start, len(runs)))
    top = yo + h  # pixel row 0 spans top-1 .. top in baseline-up units
    return [(xo + s, top - r1, e - s, r1 - r0) for (s, e), r0, r1 in out]


def build(src, out, size, wkey, ttf=None):
    style, weight = WEIGHTS[wkey]
    props, glyphs = read_bdf(os.path.join(src, f"ter-u{size}{wkey}.bdf"))
    asc, desc = props["FONT_ASCENT"], props["FONT_DESCENT"]
    family = f"FxTerm {size}"
    order = [".notdef"]
    cmap = {}
    shapes = {".notdef": []}
    advances = {".notdef": props["bbx"][0]}
    for code in sorted(glyphs):
        g = glyphs[code]
        name = f"u{code:04X}"
        order.append(name)
        cmap[code] = name
        shapes[name] = rects(g)
        advances[name] = g["adv"]
    fb = FontBuilder(asc * UNIT + desc * UNIT, isTTF=True)
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap(cmap)
    ttglyphs = {}
    for name in order:
        pen = TTGlyphPen(None)
        for x, y, w, h in shapes[name]:
            x0, y0, x1, y1 = x * UNIT, y * UNIT, (x + w) * UNIT, (y + h) * UNIT
            # Clockwise: the TrueType direction for a filled contour.
            pen.moveTo((x0, y0))
            pen.lineTo((x0, y1))
            pen.lineTo((x1, y1))
            pen.lineTo((x1, y0))
            pen.closePath()
        ttglyphs[name] = pen.glyph()
    fb.setupGlyf(ttglyphs)
    metrics = {}
    for name in order:
        lsb = min((x for x, _, _, _ in shapes[name]), default=0)
        metrics[name] = (advances[name] * UNIT, lsb * UNIT)
    fb.setupHorizontalMetrics(metrics)
    fb.setupHorizontalHeader(ascent=asc * UNIT, descent=-desc * UNIT, lineGap=0)
    copyright_ = "Copyright (C) 2020 Dimitar Toshkov Zhekov, with Reserved Font Name \"Terminus Font\"."
    fb.setupNameTable(
        {
            "copyright": copyright_,
            "familyName": family,
            "styleName": style,
            "uniqueFontIdentifier": f"FxTerm-{size}-{style}",
            "fullName": f"{family} {style}",
            "psName": f"FxTerm{size}-{style}",
            "version": "Version 4.49.1",
            "description": f"Terminus Font {size}px {style}, its bitmaps as outlines. Modified version, OFL 1.1.",
            "licenseDescription": "This Font Software is licensed under the SIL Open Font License, Version 1.1.",
            "licenseInfoURL": "https://openfontlicense.org",
        }
    )
    fb.setupOS2(
        version=4,
        usWeightClass=weight,
        fsSelection=(0x20 if wkey == "b" else 0x40) | 0x80,  # bold or regular, USE_TYPO_METRICS
        sTypoAscender=asc * UNIT,
        sTypoDescender=-desc * UNIT,
        sTypoLineGap=0,
        usWinAscent=asc * UNIT,
        usWinDescent=desc * UNIT,
        achVendID="NONE",
        sxHeight=0,
        sCapHeight=cap(glyphs) * UNIT,
    )
    fb.setupPost(isFixedPitch=1)
    # A fixed date (4.49.1's release year) keeps the build reproducible.
    stamp = 3660595200  # 2020-01-01, in seconds since 1904
    fb.setupHead(unitsPerEm=(asc + desc) * UNIT, macStyle=1 if wkey == "b" else 0, created=stamp, modified=stamp)
    fb.font["head"].flags |= 1 << 3  # integer ppem
    fb.font.flavor = "woff2"
    path = os.path.join(out, f"FxTerm-{size}{'-Bold' if wkey == 'b' else ''}.woff2")
    fb.save(path)
    if ttf:
        fb.font.flavor = None
        fb.save(os.path.join(ttf, f"fxterm_{size}{'_bold' if wkey == 'b' else ''}.ttf"))
    return path, len(order) - 1, cap(glyphs), props["bbx"][0], asc, desc


def cap(glyphs):
    w, h, xo, yo = glyphs[ord("H")]["bbx"]
    rows = glyphs[ord("H")]["rows"]
    filled = [i for i, r in enumerate(rows) if r]
    return (h + yo) - filled[0]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("src", help="the unpacked terminus-font-4.49.1 directory")
    ap.add_argument("out", help="where to write the woff2 files")
    ap.add_argument("--ttf", help="also write TTF files here, named for Android resources")
    a = ap.parse_args()
    for size in SIZES:
        for wkey in WEIGHTS:
            path, n, c, adv, asc, desc = build(a.src, a.out, size, wkey, a.ttf)
            print(f"{os.path.basename(path)}: {n} glyphs, cell {adv}x{asc + desc}, cap {c}, ascent {asc}, descent {desc}, {os.path.getsize(path)} bytes")


if __name__ == "__main__":
    sys.exit(main())
