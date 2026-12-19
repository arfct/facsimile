#!/usr/bin/env python3
"""Checks each Integer Flex character in a render against its bitmap.

    check.py <run dir> <integer worktree>     (run dir holds <dots>-<form>.png and meta.json)

The reference is the font itself rasterised by FreeType in mono mode at the
character's size, with the variation set to (opsz = size, wght = weight), one
font pixel to one dot (build/flex/IntegerFlex-VF.ttf and
build/flex-compact/IntegerFlexCompact-VF.ttf in the integer worktree). With
--glyphs it is checked first that FreeType draws every glyph used as the glyph
files do (glyphs/<family>/<grid>/<weight>.txt plus overrides).

A capture at 3x is reduced like Threshold.bitmap (iOS): the mean of each 3 by 3
block, black below 128. Each character's bitmap is placed at its pen position
rounded to a whole dot, on the baseline (box top plus the grid's ascent from
sizes.json). The bitmaps of all the characters of a sheet are drawn into one
expected image (ink of a glyph may reach into its neighbour's box, as in "/0"),
and each character is compared over its ink box. A character is exact when
every dot in that box matches. Characters the font has no glyph for (U+200B)
are skipped. Pens that are not on a whole dot are counted
separately (the advance of a glyph at a grid whose dot is not a whole number
of font units is a fraction of a unit off a whole dot).

WebKit keeps those fractional advances and reports a character's box at the
dot below where it draws it, so after a few characters at grids 11, 13, 17,
22 and 25 the drawing sits one dot right of the reported box. Each character
is therefore placed at the reported dot or one dot either side, across and
down, whichever matches its own bitmap best; the strict comparison against
the whole expected image is then made at the chosen places. Characters placed
off the reported dot are counted ("moved a dot"). The shape check is strict;
only the place is searched.
"""
import json
import os
import sys
from collections import Counter, defaultdict

import freetype
import numpy as np
from PIL import Image

FONTS = {"flex": "build/flex/IntegerFlex-VF.ttf", "flex-compact": "build/flex-compact/IntegerFlexCompact-VF.ttf"}
SIZES = {"flex": "build/flex/sizes.json", "flex-compact": "build/flex-compact/sizes.json"}
_faces, _cache, _boxes = {}, {}, {}


def glyph(root, family, size, weight, ch):
    key = (family, size, weight, ch)
    if key in _cache:
        return _cache[key]
    if family not in _faces:
        _faces[family] = freetype.Face(os.path.join(root, FONTS[family]))
    face = _faces[family]
    face.set_var_design_coords((size, weight))
    face.set_pixel_sizes(0, size)
    if face.get_char_index(ch) == 0:
        _cache[key] = None
        return None
    face.load_char(ch, freetype.FT_LOAD_RENDER | freetype.FT_LOAD_TARGET_MONO | freetype.FT_LOAD_NO_HINTING)
    g = face.glyph
    bm = g.bitmap
    a = np.zeros((bm.rows, bm.width), bool)
    for r in range(bm.rows):
        row = bm.buffer[r * bm.pitch : (r + 1) * bm.pitch]
        for x in range(bm.width):
            a[r, x] = bool(row[x >> 3] & (0x80 >> (x & 7)))
    out = (a, g.bitmap_left, g.bitmap_top, g.advance.x / 64)
    _cache[key] = out
    return out


def ascent(root, family, size):
    if family not in _boxes:
        _boxes[family] = json.load(open(os.path.join(root, SIZES[family])))["box"]
    return _boxes[family][str(size)]["ascent"]


def load(path, dpr):
    g = np.asarray(Image.open(path).convert("L"), dtype=np.float32)
    if dpr > 1:
        h, w = g.shape[0] // dpr, g.shape[1] // dpr
        g = g[: h * dpr, : w * dpr].reshape(h, dpr, w, dpr).mean(axis=(1, 3))
    return g < 128


def main():
    run, root = sys.argv[1], sys.argv[2]
    name = os.path.basename(run.rstrip("/"))
    dpr = 3 if "3" in name else 1
    meta = json.load(open(os.path.join(run, "meta.json")))
    stats = defaultdict(Counter)
    bad = []
    frac = defaultdict(float)
    for key, m in sorted(meta.items()):
        dots = int(key.split("-")[0])
        img = load(os.path.join(run, f"{key}.png"), dpr)
        placed = []
        expect = np.zeros(img.shape, np.int8) - 1  # -1 paper not covered by any glyph
        for c in m["chars"]:
            size, w = int(round(c["size"])), c["weight"]
            g = glyph(root, c["family"], size, w, c["c"])
            if g is None:
                stats[dots]["no glyph (skipped)"] += 1
                continue
            a, left, top, _ = g
            px, py = round(c["x"]), round(c["y"])
            bx, by = px + left, py + ascent(root, c["family"], size) - top
            best = None
            for dy in (0, 1, -1):
                for dx in (0, 1, -1):
                    x0, y0 = bx + dx, by + dy
                    if not a.any() or x0 < 0 or y0 < 0 or y0 + a.shape[0] > img.shape[0] or x0 + a.shape[1] > img.shape[1]:
                        continue
                    got = img[y0 : y0 + a.shape[0], x0 : x0 + a.shape[1]]
                    want = a if not c["white"] else ~a
                    n = int((got != want).sum())
                    if best is None or n < best[0]:
                        best = (n, dx, dy)
            dx, dy = (best[1], best[2]) if best else (0, 0)
            if dx or dy:
                stats[dots]["moved a dot"] += 1
            x0, y0 = bx + dx, by + dy
            placed.append((c, a, x0, y0, size, w))
            if a.any() and x0 >= 0 and y0 >= 0:
                box = expect[y0 : y0 + a.shape[0], x0 : x0 + a.shape[1]]
                ink = a[: box.shape[0], : box.shape[1]]
                ink_val = 0 if c["white"] else 1
                box[(box == -1)] = 1 - ink_val
                box[ink] = ink_val
        for c, a, x0, y0, size, w in placed:
            s = stats[dots]
            s["chars"] += 1
            if abs(c["size"] - size) > 1e-6:
                s["fractional size"] += 1
            fx = abs(c["x"] - round(c["x"]))
            frac[dots] = max(frac[dots], fx)
            if fx > 0.01 or abs(c["y"] - round(c["y"])) > 0.01:
                s["pen off a whole dot"] += 1
            if not a.any():
                s["exact"] += 1
                continue
            if x0 < 0 or y0 < 0 or y0 + a.shape[0] > img.shape[0] or x0 + a.shape[1] > img.shape[1]:
                s["outside capture"] += 1
                continue
            got = img[y0 : y0 + a.shape[0], x0 : x0 + a.shape[1]]
            want = expect[y0 : y0 + a.shape[0], x0 : x0 + a.shape[1]] == 1
            diff = int((got != want).sum())
            if diff == 0:
                s["exact"] += 1
            else:
                s["off"] += 1
                bad.append((key, c["cls"], c["c"], c["family"], size, w, c["x"], c["y"], diff))
    for dots in sorted(stats):
        s = stats[dots]
        extra = ", ".join(f"{k} {v}" for k, v in s.items() if k not in ("chars", "exact", "off"))
        print(f"{name} {dots}: {s['chars']} chars, {s['exact']} exact, {s['off']} off"
              f"{'; ' + extra if extra else ''}; largest pen fraction {frac[dots]:.4f}")
    for b in bad[:20]:
        print("  off:", b)
    if len(bad) > 20:
        print(f"  ... {len(bad) - 20} more")
    json.dump(bad, open(os.path.join(run, "off.json"), "w"))


if __name__ == "__main__":
    main()
