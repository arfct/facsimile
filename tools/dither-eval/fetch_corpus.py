"""Build the held-out dithering test corpus in tools/dither-eval/corpus/.

    uv run --with numpy --with pillow --with scikit-image python tools/dither-eval/fetch_corpus.py

Writes corpus/<W>/<name>.png for W in 384 and 576: 8-bit grayscale luminance
(255 = white) at the printer's own dots, the input every method is given.

Photos (the statistical test set):
  kodim01..kodim24  Kodak Lossless True Color Image Suite (r0k.us mirror).
                    Free for any use per Kodak's release of the suite.
  astronaut         NASA portrait of Eileen Collins, public domain, bundled
                    with scikit-image (skimage.data.astronaut). A face.

Synthetic (descriptive tests, not in the paired photo statistics):
  ramp      linear 0..255 left to right, 128 rows.
  wedge     48x48 patches at luminance 230..254 (highlights) and 1..25
            (shadows), plus pure 255 and 0 patches; see WEDGE below.
  text      a text and line-art page: anti-aliased type at several sizes,
            hairlines, a zone plate. Rendered at 4x then downscaled.
  flat-LLL  W x 256 flat grey at luminance LLL (texture tests).

The photo pipeline matches server/public/render/render.js: scale the RGB
image to W dots across (canvas drawImage; here PIL Lanczos, a high-quality
filter), then lum = 0.2126 R + 0.7152 G + 0.0722 B on the sRGB code values,
rounded to 8 bits so every method, old or new, sees the same input.
"""

import io
import json
import sys
import urllib.request
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
CORPUS = HERE / "corpus"
RAW = CORPUS / "raw"
WIDTHS = (384, 576)
KODAK = "https://r0k.us/graphics/kodak/kodak/kodim{:02d}.png"
FLAT_DARKNESS = (0.02, 0.05, 0.10, 0.25, 1 / 3, 0.50, 2 / 3, 0.75, 0.90, 0.95, 0.98)
PATCH = 48
HIGHLIGHTS = list(range(254, 229, -1))  # luminance 254..230: darkness 0.4%..9.8%
SHADOWS = list(range(1, 26))  # luminance 1..25: darkness 90.2%..99.6%


def lum_of(rgb: Image.Image, w: int) -> np.ndarray:
    rgb = rgb.convert("RGB")
    h = max(1, round(rgb.height * w / rgb.width))
    rgb = rgb.resize((w, h), Image.LANCZOS)
    a = np.asarray(rgb, dtype=np.float64)
    lum = 0.2126 * a[..., 0] + 0.7152 * a[..., 1] + 0.0722 * a[..., 2]
    return np.clip(np.rint(lum), 0, 255).astype(np.uint8)


def fetch_photos() -> dict:
    RAW.mkdir(parents=True, exist_ok=True)
    photos = {}
    for k in range(1, 25):
        p = RAW / f"kodim{k:02d}.png"
        if not p.exists():
            url = KODAK.format(k)
            print("fetch", url, file=sys.stderr)
            req = urllib.request.Request(url, headers={"User-Agent": "facsimile-dither-eval"})
            p.write_bytes(urllib.request.urlopen(req, timeout=60).read())
        photos[p.stem] = Image.open(p)
    from skimage import data

    photos["astronaut"] = Image.fromarray(data.astronaut())
    return photos


def wedge(w: int):
    """Patches in rows; returns image and a list of (level, y0, x0)."""
    per_row = w // PATCH
    rows = []
    for levels, pad in ((HIGHLIGHTS + [255], 255), (SHADOWS + [0], 0)):
        levels = list(levels)
        while len(levels) % per_row:
            levels.append(pad)
        rows += [levels[i : i + per_row] for i in range(0, len(levels), per_row)]
    img = np.full((len(rows) * PATCH, w), 255, np.uint8)
    layout = []
    for r, row in enumerate(rows):
        for c, lv in enumerate(row):
            img[r * PATCH : (r + 1) * PATCH, c * PATCH : (c + 1) * PATCH] = lv
            layout.append((int(lv), r * PATCH, c * PATCH))
    return img, layout


def text_page(w: int) -> np.ndarray:
    s = 4
    W, H = w * s, int(w * 1.1) * s
    im = Image.new("L", (W, H), 255)
    d = ImageDraw.Draw(im)
    font = "/System/Library/Fonts/Helvetica.ttc"
    y = 8 * s
    for pt in (40, 24, 16, 12, 9, 7):
        try:
            f = ImageFont.truetype(font, pt * s)
        except OSError:
            f = ImageFont.load_default()
        d.text((8 * s, y), f"Facsimile {pt}px: The quick brown fox jumps 0123456789", font=f, fill=0)
        y += int(pt * 1.5) * s
    # Hairlines of decreasing weight and slanted lines.
    for i, lw in enumerate((2.0, 1.0, 0.5, 0.35)):
        yy = y + i * 10 * s
        d.line([(8 * s, yy), (W - 8 * s, yy)], fill=0, width=max(1, int(lw * s)))
    y += 50 * s
    for i in range(24):
        d.line([(8 * s + i * 6 * s, y), (8 * s + i * 9 * s, y + 80 * s)], fill=0, width=s)
    # Grey text, a grey bar.
    try:
        f = ImageFont.truetype(font, 14 * s)
    except OSError:
        f = ImageFont.load_default()
    d.text((W // 2, y), "grey 50% text", font=f, fill=128)
    d.rectangle([W // 2, y + 24 * s, W - 8 * s, y + 40 * s], fill=170)
    y += 90 * s
    # Zone plate in the remaining area (aliasing / moire).
    zh = H - y - 8 * s
    if zh > 0:
        yy, xx = np.mgrid[0:zh, 0:W].astype(np.float64)
        cx, cy = W / 2, zh / 2
        r2 = ((xx - cx) ** 2 + (yy - cy) ** 2) / (s * s)
        z = 0.5 + 0.5 * np.cos(np.pi * r2 / (2.2 * max(zh / s, w)))
        im.paste(Image.fromarray((z * 255).astype(np.uint8)), (0, y))
    small = im.resize((w, H // s), Image.LANCZOS)
    return np.asarray(small, dtype=np.uint8)


def main() -> None:
    photos = fetch_photos()
    meta = {"photos": sorted(photos), "synthetic": {}, "widths": list(WIDTHS)}
    for w in WIDTHS:
        out = CORPUS / str(w)
        out.mkdir(parents=True, exist_ok=True)
        for name, im in photos.items():
            Image.fromarray(lum_of(im, w)).save(out / f"{name}.png")
        ramp = np.tile(np.rint(np.linspace(0, 255, w)).astype(np.uint8), (128, 1))
        Image.fromarray(ramp).save(out / "ramp.png")
        img, layout = wedge(w)
        Image.fromarray(img).save(out / "wedge.png")
        meta["synthetic"].setdefault("wedge_layout", {})[str(w)] = layout
        Image.fromarray(text_page(w)).save(out / "text.png")
        for g in FLAT_DARKNESS:
            lv = int(round(255 * (1 - g)))
            Image.fromarray(np.full((256, w), lv, np.uint8)).save(out / f"flat-{lv:03d}.png")
    meta["synthetic"]["flats"] = [int(round(255 * (1 - g))) for g in FLAT_DARKNESS]
    meta["synthetic"]["patch"] = PATCH
    (CORPUS / "meta.json").write_text(json.dumps(meta, indent=1))
    print("corpus:", CORPUS, sum(1 for _ in CORPUS.glob("*/*.png")), "images")


if __name__ == "__main__":
    main()
