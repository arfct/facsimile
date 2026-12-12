#!/usr/bin/env python3
"""Draw the icons and the Play feature graphic from the app icon and the logo.

    uv run --with pillow --with fonttools --with brotli python .artifact/src/make_art.py

- .artifact/icon.png: the iOS app icon as it is, 1024 x 1024, unmasked.
- .artifact/play/icon-512.png: the same picture at 512 x 512. Play masks it.
- .artifact/play/feature-graphic-1024x500.png: the wordmark on white with the
  subtitle under it in Roboto Mono, the face the faxes are set in. Everything
  sits in the middle, because Play crops the edges on some surfaces.

The skill's brand.py draws a mark on a dark gradient with the name beside it.
Here the mark is the name, in black on white, so this draws it directly.
"""
import io
from pathlib import Path
from fontTools.ttLib import TTFont
from PIL import Image, ImageDraw, ImageFont, ImageOps

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / ".artifact"
TAGLINE = "YOUR PHONE NUMBER TAKES FAXES"

icon = Image.open(ROOT / "ios/Facsimile/Assets.xcassets/AppIcon.appiconset/AppIcon.png").convert("RGB")
assert icon.size == (1024, 1024)
icon.save(OUT / "icon.png", optimize=True)
icon.resize((512, 512), Image.LANCZOS).save(OUT / "play/icon-512.png", optimize=True)

logo = Image.open(ROOT / "docs/design/logo/d2-condensed.png").convert("L")
mark = logo.crop(ImageOps.invert(logo).getbbox())

# Roboto Mono ships as woff2 for the renderer; Pillow wants sfnt.
face = TTFont(ROOT / "server/public/fonts/RobotoMono.woff2")
face.flavor = None
buf = io.BytesIO()
face.save(buf)
buf.seek(0)
font = ImageFont.truetype(buf, 30)
try:
    font.set_variation_by_axes([500])
except OSError:
    pass

W, H = 1024, 500
g = Image.new("L", (W, H), 255)
mh = 250
m = mark.resize((round(mark.width * mh / mark.height), mh), Image.LANCZOS)
pen = ImageDraw.Draw(g)
tw = pen.textlength(TAGLINE, font=font)
gap, th = 44, 30
top = (H - (mh + gap + th)) // 2
assert m.width < W - 2 * 200 and tw < W - 2 * 150, (m.width, tw)
g.paste(m, ((W - m.width) // 2, top))
pen.text(((W - tw) / 2, top + mh + gap), TAGLINE, font=font, fill=0)
g.convert("RGB").save(OUT / "play/feature-graphic-1024x500.png", optimize=True)
print("mark", m.size, "tagline", round(tw))
