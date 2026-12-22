"""Dither the printer photos into the small pictures in the printers table.

Each photo in tools/photos/printers/ is a maker's product shot on white. The
script trims the white, centres the printer on a square, and dithers it with
tools/dither-photo.py at DOTS dots across. It then scales the result up
nearest neighbour by SCALE and writes it to site/img/printers/. The site shows
each picture at DOTS * 1.5 CSS pixels, in the light copy in both appearances,
like the other photos.

    uv run --with pillow python tools/printer-photos.py
"""

import importlib.util
from pathlib import Path

from PIL import Image, ImageChops, ImageOps

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "tools/photos/printers"
OUT = ROOT / "site/img/printers"
DOTS = 80
SCALE = 3
MARGIN = 0.12
# Below 1 the gamma lightens the midtones, so a white printer stays white.
CONTRAST, GAMMA, SHARPEN = 1.0, 0.8, 60

spec = importlib.util.spec_from_file_location("dither_photo", ROOT / "tools/dither-photo.py")
dither_photo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dither_photo)
dither_photo.DOTS = DOTS


def square(img: Image.Image) -> Image.Image:
    rgb = img.convert("RGB")
    # Anything lighter than 240 counts as background.
    diff = ImageChops.difference(rgb, Image.new("RGB", rgb.size, "white")).convert("L")
    box = diff.point(lambda v: 255 if v > 15 else 0).getbbox() or (0, 0, *rgb.size)
    rgb = rgb.crop(box)
    side = round(max(rgb.size) * (1 + 2 * MARGIN))
    sq = Image.new("RGB", (side, side), "white")
    sq.paste(rgb, ((side - rgb.width) // 2, (side - rgb.height) // 2))
    return sq


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    for src in sorted(SRC.glob("*.jpg")):
        dots = dither_photo.dither(square(ImageOps.exif_transpose(Image.open(src))), CONTRAST, GAMMA, SHARPEN)
        out = dots.resize((DOTS * SCALE, dots.height * SCALE), Image.NEAREST).convert("1", dither=Image.NONE)
        path = OUT / (src.stem + ".png")
        out.save(path, optimize=True)
        print(path.relative_to(ROOT), out.size)


if __name__ == "__main__":
    main()
