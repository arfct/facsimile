#!/usr/bin/env python3
"""Checks each FxTerm character in a render against its Terminus bitmap.

    check.py <run dir> <bdf dir>     (run dir holds <dots>-<form>.png and meta.json)

A capture at 3x is reduced like Threshold.bitmap (iOS): the mean of each 3 by 3
block, black below 128. For every character it compares the cell (advance by
font height, in dots) with the glyph drawn k dots to a font pixel at the
recorded pen position. Prints per head the characters checked, those exact,
and those off with how many dots differ.
"""
import json
import os
import sys
from collections import defaultdict

import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(__file__))


def read_bdf(path):
    glyphs, props = {}, {}
    with open(path, encoding="latin-1") as f:
        lines = iter(f.read().splitlines())
    for line in lines:
        k, _, rest = line.partition(" ")
        if k in ("FONT_ASCENT", "FONT_DESCENT"):
            props[k] = int(rest)
        elif k == "STARTCHAR":
            g = {}
            for line in lines:
                k, _, rest = line.partition(" ")
                if k == "ENCODING":
                    g["code"] = int(rest)
                elif k == "DWIDTH":
                    g["adv"] = int(rest.split()[0])
                elif k == "BBX":
                    g["bbx"] = [int(v) for v in rest.split()]
                elif k == "BITMAP":
                    rows = []
                    for line in lines:
                        if line == "ENDCHAR":
                            break
                        rows.append(int(line, 16))
                    g["rows"] = rows
                    break
            glyphs[g["code"]] = g
    return props, glyphs


FONTS = {}


def cell(px, bold, code, bdf):
    key = (px, bold)
    if key not in FONTS:
        FONTS[key] = read_bdf(os.path.join(bdf, f"ter-u{px}{'b' if bold else 'n'}.bdf"))
    props, glyphs = FONTS[key]
    g = glyphs.get(code)
    if g is None:
        return None
    asc, desc = props["FONT_ASCENT"], props["FONT_DESCENT"]
    a = np.zeros((asc + desc, g["adv"]), bool)
    w, h, xo, yo = g["bbx"]
    nb = ((w + 7) // 8) * 8
    for r, bits in enumerate(g["rows"]):
        y = asc - (yo + h) + r
        for x in range(w):
            if bits >> (nb - 1 - x) & 1 and 0 <= y < a.shape[0] and 0 <= xo + x < a.shape[1]:
                a[y, xo + x] = True
    return a


def load(path, dpr):
    g = np.asarray(Image.open(path).convert("L"), dtype=np.float32)
    if dpr > 1:
        h, w = g.shape[0] // dpr, g.shape[1] // dpr
        g = g[: h * dpr, : w * dpr].reshape(h, dpr, w, dpr).mean(axis=(1, 3))
    return g < 128


def main():
    run, bdf = sys.argv[1], sys.argv[2]
    dpr = 3 if "3" in os.path.basename(run.rstrip("/")) else 1
    meta = json.load(open(os.path.join(run, "meta.json")))
    stats = defaultdict(lambda: [0, 0, 0])
    bad = []
    for key, m in sorted(meta.items()):
        dots = int(key.split("-")[0])
        img = load(os.path.join(run, f"{key}.png"), dpr)
        for c in m["chars"]:
            k = round(c["size"] / c["px"])
            g = cell(c["px"], c["bold"], ord(c["c"]), bdf)
            s = stats[dots]
            s[0] += 1
            if g is None:
                continue
            want = np.kron(g, np.ones((k, k), bool))
            if c["white"]:
                want = ~want
            x, y = round(c["x"]), round(c["y"])
            off = abs(c["x"] - x) > 0.01 or abs(c["y"] - y) > 0.01
            got = img[y : y + want.shape[0], x : x + want.shape[1]]
            if got.shape != want.shape:
                continue
            # Ink must be black; the cell may touch rules, so only ink is compared
            # strictly, plus white inside the glyph's own bounding box.
            ink = want if not c["white"] else ~want
            ys, xs = np.nonzero(ink)
            if len(ys) == 0:
                s[1] += 1
                continue
            box = (slice(ys.min(), ys.max() + 1), slice(xs.min(), xs.max() + 1))
            diff = int((got[box] != want[box]).sum())
            if diff == 0 and not off:
                s[1] += 1
            else:
                s[2] += 1
                bad.append((key, c["cls"], c["c"], c["x"], c["y"], diff))
    for dots in sorted(stats):
        n, ok, off = stats[dots]
        print(f"{os.path.basename(run.rstrip('/'))} {dots}: {n} chars, {ok} exact, {off} off")
    for b in bad[:15]:
        print("  off:", b)
    if len(bad) > 15:
        print(f"  ... {len(bad) - 15} more")


if __name__ == "__main__":
    main()
