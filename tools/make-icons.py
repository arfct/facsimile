#!/usr/bin/env python3
"""Make the raster icons and the site's wordmark from the logo files.

    uv run --with resvg-py --with pillow python tools/make-icons.py

Sources, in docs/design/logo/: fax.svg (the FAX mark) and facsimile.svg
(the FACSIMILE wordmark). The app icons are not made here:

- iOS uses the Icon Composer bundle ios/Facsimile/AppIcon.icon, which Xcode
  renders for every appearance.
- Android uses drawable/ic_launcher_foreground.xml, fax.svg's path as a
  vector drawable inside the adaptive icon's 66 dp safe circle.

This script writes:

- site/img/wordmark.svg: facsimile.svg, used as the header's mask.
- site/favicon.png (96), site/img/icon.png (180, the touch icon),
  .artifact/icon.png (1024) and .artifact/play/icon-512.png (512): FAX in
  black on white across the same share of the width as the iOS icon, no alpha.
"""
import io
import os
import shutil

import resvg_py
from PIL import Image

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
LOGO = os.path.join(ROOT, "docs/design/logo")

shutil.copy(os.path.join(LOGO, "facsimile.svg"), os.path.join(ROOT, "site/img/wordmark.svg"))

# The mark rendered once, large, then placed on white at each size.
mark = Image.open(io.BytesIO(bytes(resvg_py.svg_to_bytes(
    svg_path=os.path.join(LOGO, "fax.svg"), width=2048)))).convert("RGBA")

# Icon Composer draws the 245-wide mark at scale 2.8 on its 1024 canvas
# (ios/Facsimile/AppIcon.icon/icon.json): 67% of the width.
SHARE = 245 * 2.8 / 1024

for path, size in [
    ("site/favicon.png", 96),
    ("site/img/icon.png", 180),
    (".artifact/icon.png", 1024),
    (".artifact/play/icon-512.png", 512),
]:
    w = round(size * SHARE)
    m = mark.resize((w, round(mark.height * w / mark.width)), Image.LANCZOS)
    icon = Image.new("RGBA", (size, size), (255, 255, 255, 255))
    icon.alpha_composite(m, ((size - m.width) // 2, (size - m.height) // 2))
    icon.convert("RGB").save(os.path.join(ROOT, path))
