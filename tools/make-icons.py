#!/usr/bin/env python3
"""Make the app icons from the logo, docs/design/logo/d2-condensed.png.

    uv run --with pillow python tools/make-icons.py

- iOS: the logo on white, 1024 x 1024, no alpha.
- Android: an adaptive icon. The foreground is the logo scaled into the
  middle 61% of 432 x 432, inside the safe zone the launcher's mask keeps;
  the monochrome layer is the same drawing in black on clear.
"""
import os
from PIL import Image, ImageOps

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
logo = Image.open(os.path.join(ROOT, "docs/design/logo/d2-condensed.png")).convert("L")
mark = logo.crop(ImageOps.invert(logo).getbbox())

# iOS: the mark across 84% of the width.
ios = Image.new("L", (1024, 1024), 255)
w = round(1024 * 0.84)
m = mark.resize((w, round(mark.height * w / mark.width)), Image.LANCZOS)
ios.paste(m, ((1024 - m.width) // 2, (1024 - m.height) // 2))
ios.convert("RGB").save(os.path.join(ROOT, "ios/Facsimile/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))

# Android: black with alpha from the mark's ink.
w = round(432 * 0.61)
m = mark.resize((w, round(mark.height * w / mark.width)), Image.LANCZOS)
alpha = Image.new("L", (432, 432), 0)
alpha.paste(ImageOps.invert(m), ((432 - m.width) // 2, (432 - m.height) // 2))
fg = Image.new("RGBA", (432, 432), (0, 0, 0, 255))
fg.putalpha(alpha)
fg.save(os.path.join(ROOT, "android/app/src/main/res/drawable-nodpi/ic_launcher_foreground.png"))
