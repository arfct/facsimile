#!/usr/bin/env python3
"""Before/after pairs, 1-bit, nearest-neighbour enlarged, plus an index.html.

    compare.py <out dir with before/ and after/> <dest dir>
"""
import json
import os
import sys

import numpy as np
from PIL import Image, ImageDraw

src, dest = sys.argv[1], sys.argv[2]
os.makedirs(dest, exist_ok=True)
HEADS = [384, 576, 360, 512, 192]
RUNS = [("chromium1", 1, "Chromium"), ("webkit3-ios", 3, "WebKit at 3x, reduced 3 by 3 as iOS")]
FORMS = ["standard", "addressed", "stamp", "banner", "urgent", "light", "count",
         "inverse", "attention", "poster", "routing", "phone", "plain"]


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
            a = bits(f"{src}/before/{run}/{dots}-{form}.png", dpr)
            b = bits(f"{src}/after/{run}/{dots}-{form}.png", dpr)
            h = max(a.shape[0], b.shape[0])
            gap = 8
            canvas = np.ones((h + 14, a.shape[1] + gap + b.shape[1]), bool)
            canvas[14 : 14 + a.shape[0], : a.shape[1]] = a
            canvas[14 : 14 + b.shape[0], a.shape[1] + gap :] = b
            canvas[:, a.shape[1] : a.shape[1] + gap] = False
            img = Image.fromarray((canvas * 255).astype(np.uint8)).convert("1")
            d = ImageDraw.Draw(img)
            d.text((2, 1), "BEFORE", fill=0)
            d.text((a.shape[1] + gap + 2, 1), "AFTER", fill=0)
            img = img.resize((img.width * zoom, img.height * zoom), Image.NEAREST)
            name = f"{run}-{dots}-{form}.png"
            img.save(f"{dest}/{name}", optimize=True)
            rows.append((title, dots, form, name))

html = ["<!doctype html><meta charset=utf-8><title>Facsimile: Terminus applied</title>",
        "<style>body{font:14px system-ui;margin:24px;background:#ddd}img{image-rendering:pixelated;display:block;margin:4px 0 24px;background:#fff}</style>",
        "<h1>Terminus (FxTerm) in the renderer, before and after</h1>",
        "<p>Each pair: origin/main on the left, branch 9-terminus on the right. 1-bit, enlarged by whole multiples, nearest neighbour.</p>"]
cur = None
for title, dots, form, name in rows:
    if (title, dots) != cur:
        cur = (title, dots)
        html.append(f"<h2>{title}, {dots} dots</h2>")
    html.append(f"<h3>{form}</h3><img src='{name}' width='{Image.open(f'{dest}/{name}').width // 2}'>")
open(f"{dest}/index.html", "w").write("\n".join(html))
print(len(rows), "pairs")
