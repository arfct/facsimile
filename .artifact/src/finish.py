#!/usr/bin/env python3
"""Copy chosen simulator captures into a display-size folder, flattened to RGB.

    uv run --with pillow python .artifact/src/finish.py <out-dir> <roll> <printing> <photo> <compose> <widget>

simctl writes RGBA; both stores refuse alpha. The order of the arguments is the
order of the set, and the names say what each frame is.
"""
import sys
from pathlib import Path
from PIL import Image

NAMES = ["01-roll", "02-printing", "03-photo-fax", "04-compose", "05-widget"]
out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
for name, src in zip(NAMES, sys.argv[2:], strict=True):
    im = Image.open(src)
    flat = Image.new("RGB", im.size, (255, 255, 255))
    flat.paste(im.convert("RGBA"), mask=im.convert("RGBA").getchannel("A"))
    flat.save(out / f"{name}.png", optimize=True)
    print(out / f"{name}.png", flat.size)
