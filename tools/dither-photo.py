"""Dither a photo into a site image the way Facsimile prints one.

Scales the photo to 384 dots across, applies Atkinson dithering with the same
luminance weights and threshold as server/public/render/render.js, then scales
up nearest neighbour to 928 px wide like the other site images. Writes a light
copy (black ink on white) and a dark copy (white ink on black). The site shows
photos in the light copy in both appearances, so a photo is never a negative.

    uv run --with pillow python tools/dither-photo.py SRC OUT [--contrast 1.2] [--gamma 1.4] [--sharpen 120]

OUT is the light file, such as site/img/bath.png; the dark copy is written
beside it as bath-dark.png.
"""

import argparse
from pathlib import Path

from PIL import Image, ImageEnhance, ImageFilter, ImageOps

DOTS = 384
OUT_W = 928
SPREAD = [(1, 0), (2, 0), (-1, 1), (0, 1), (1, 1), (0, 2)]


def dither(img: Image.Image, contrast: float, gamma: float, sharpen: int) -> Image.Image:
    # Tone first: a soft, pale photo dithers to a flat grey field, so stretch
    # the levels, darken the midtones and sharpen edges at the printer's size.
    rgb = ImageOps.autocontrast(img.convert("RGB"), cutoff=1)
    h = max(1, round(rgb.height * DOTS / rgb.width))
    rgb = rgb.resize((DOTS, h), Image.LANCZOS)
    if contrast != 1:
        rgb = ImageEnhance.Contrast(rgb).enhance(contrast)
    if gamma != 1:
        rgb = rgb.point(lambda v: round(255 * (v / 255) ** gamma))
    if sharpen:
        rgb = rgb.filter(ImageFilter.UnsharpMask(radius=2, percent=sharpen, threshold=2))
    px = rgb.load()
    lum = [
        [0.2126 * px[x, y][0] + 0.7152 * px[x, y][1] + 0.0722 * px[x, y][2] for x in range(DOTS)]
        for y in range(h)
    ]
    for y in range(h):
        row = lum[y]
        for x in range(DOTS):
            old = row[x]
            v = 0 if old < 128 else 255
            err = (old - v) / 8
            row[x] = v
            for dx, dy in SPREAD:
                nx, ny = x + dx, y + dy
                if 0 <= nx < DOTS and ny < h:
                    lum[ny][nx] += err
    out = Image.new("L", (DOTS, h))
    out.putdata([int(v) for row in lum for v in row])
    return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("out")
    ap.add_argument("--contrast", type=float, default=1.0)
    ap.add_argument("--gamma", type=float, default=1.0, help="above 1 darkens the midtones")
    ap.add_argument("--sharpen", type=int, default=0, help="unsharp mask percent")
    a = ap.parse_args()
    dots = dither(Image.open(a.src), a.contrast, a.gamma, a.sharpen)
    out_h = round(dots.height * OUT_W / DOTS)
    light = dots.resize((OUT_W, out_h), Image.NEAREST).convert("1", dither=Image.NONE)
    dark = Image.eval(dots, lambda v: 255 - v).resize((OUT_W, out_h), Image.NEAREST).convert("1", dither=Image.NONE)
    out = Path(a.out)
    light.save(out, optimize=True)
    dark.save(out.with_name(out.stem + "-dark" + out.suffix), optimize=True)
    print(out, light.size)


if __name__ == "__main__":
    main()
