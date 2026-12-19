#!/usr/bin/env python3
"""Three columns per form: origin/main (Roboto Flex), 9-terminus (FxTerm) and
9-integer-flex (Integer Flex). 1-bit, nearest-neighbour enlarged, plus an
index.html.

    compare.py <out dir with main/, terminus/ and flex/> <dest dir>
"""
import json
import os
import sys

import numpy as np
from PIL import Image, ImageDraw

src, dest = sys.argv[1], sys.argv[2]
os.makedirs(dest, exist_ok=True)
HEADS = [384, 576, 360, 512, 192]
RUNS = [("chromium1", 1, "Chromium"), ("webkit3-ios", 3, "WebKit at 3x with smoothing on, reduced 3 by 3 as iOS")]
FORMS = ["standard", "addressed", "stamp", "banner", "urgent", "light", "count",
         "inverse", "attention", "poster", "routing", "phone", "plain"]
COLS = [("main", "MAIN: ROBOTO FLEX"), ("terminus", "9-TERMINUS: FXTERM"), ("flex", "9-INTEGER-FLEX")]


def bits(path, dpr):
    g = np.asarray(Image.open(path).convert("L"), dtype=np.float32)
    if dpr > 1:
        h, w = g.shape[0] // dpr, g.shape[1] // dpr
        g = g[: h * dpr, : w * dpr].reshape(h, dpr, w, dpr).mean(axis=(1, 3))
    return g >= 128  # True is paper


rows = []
for run, dpr, title in RUNS:
    for dots in HEADS:
        zoom = 4 if dots == 192 else 2
        for form in FORMS:
            ims = [bits(f"{src}/{col}/{run}/{dots}-{form}.png", dpr) for col, _ in COLS]
            h = max(a.shape[0] for a in ims)
            gap = 8
            w = sum(a.shape[1] for a in ims) + gap * (len(ims) - 1)
            canvas = np.ones((h + 14, w), bool)
            x = 0
            xs = []
            for i, a in enumerate(ims):
                canvas[14 : 14 + a.shape[0], x : x + a.shape[1]] = a
                xs.append(x)
                x += a.shape[1]
                if i < len(ims) - 1:
                    canvas[:, x : x + gap] = False
                    x += gap
            img = Image.fromarray((canvas * 255).astype(np.uint8)).convert("1")
            d = ImageDraw.Draw(img)
            for x0, (_, label) in zip(xs, COLS):
                d.text((x0 + 2, 1), label, fill=0)
            img = img.resize((img.width * zoom, img.height * zoom), Image.NEAREST)
            name = f"{run}-{dots}-{form}.png"
            img.save(f"{dest}/{name}", optimize=True)
            rows.append((run, title, dots, form, name))

html = ["<!doctype html><meta charset=utf-8><title>Facsimile: Integer Flex applied</title>",
        "<style>body{font:14px system-ui;margin:24px;background:#ddd}img{image-rendering:pixelated;display:block;margin:4px 0 24px;background:#fff}"
        "nav a{margin-right:12px}</style>",
        "<h1>Integer Flex in the renderer, beside Roboto Flex and Terminus</h1>",
        "<p>Each row: origin/main (Roboto Flex) on the left, branch 9-terminus (FxTerm) in the middle, branch 9-integer-flex on the right. "
        "1-bit, enlarged by whole multiples (2, or 4 at 192), nearest neighbour. Shown at one image pixel to one screen pixel per enlarged dot.</p>"]
heads_nav = []
for run, _, title in RUNS:
    heads_nav.append(" ".join(f"<a href='#{run}-{d}'>{title.split(' ')[0]} {d}</a>" for d in HEADS))
html.append("<nav>" + "<br>".join(heads_nav) + "</nav>")
cur = None
for run, title, dots, form, name in rows:
    if (title, dots) != cur:
        cur = (title, dots)
        html.append(f"<h2 id='{run}-{dots}'>{title}, {dots} dots</h2>")
    html.append(f"<h3>{form}</h3><img src='{name}' width='{Image.open(f'{dest}/{name}').width // 2}' loading=lazy>")
open(f"{dest}/index.html", "w").write("\n".join(html))
print(len(rows), "rows")
