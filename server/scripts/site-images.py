#!/usr/bin/env python3
"""Make the site's pictures and textures: site/img/*.png, site/favicon.png.

    uv run --with pillow --with numpy python server/scripts/site-images.py <captures dir>

<captures dir> holds the store captures 01-roll.png, 02-printing.png,
03-photo-fax.png, 04-compose.png and 05-widget.png (1320 x 2868), from
.artifact/app-store/iphone-6.9/ on the store-assets branch. Each is cropped to
the part with no small type the renderer garbles, then put through a
threshold and a coarse halftone, as if it had been faxed: 1-bit PNG, black
and white only. The textures (speckle, dropout, edge, streak) are 1-bit noise
used as CSS masks. Everything is seeded, so a rerun gives the same files.
"""
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter, ImageOps

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "site" / "img"
LOGO = ROOT / "docs" / "design" / "logo" / "d2-condensed.png"
rng = np.random.default_rng(384)

# A clustered-dot screen, 4 x 4, drawn at 2 px a cell: a coarse halftone.
SCREEN = np.array([[12, 5, 6, 13], [4, 0, 1, 7], [11, 3, 2, 8], [15, 10, 9, 14]])


def halftone(im, black=120, white=250, cell=2):
    """Black under `black`, white over `white`, dots between."""
    v = np.asarray(im.convert("L"), dtype=np.float32)
    h, w = v.shape
    t = np.kron(SCREEN, np.ones((cell, cell)))
    t = np.tile(t, (h // t.shape[0] + 1, w // t.shape[1] + 1))[:h, :w]
    level = np.clip((v - black) / (white - black), 0, 1)  # 0 black .. 1 white
    return level * 16 > t + 0.5


def save_bits(white, name):
    """The picture, and its negative for the dark page."""
    for bits, out in ((white, name), (~white, name.replace(".png", "-dark.png"))):
        Image.fromarray(np.where(bits, 255, 0).astype(np.uint8)).convert("1").save(OUT / out, optimize=True)
    print(name, white.shape[1], "x", white.shape[0], (OUT / name).stat().st_size // 1024, "KB")


def capture(src, box, name, **kw):
    save_bits(halftone(Image.open(src).convert("RGB").crop(box), **kw), name)


def mask(alpha, name):
    """A black image whose alpha is `alpha` (bool array): a CSS mask."""
    a = np.where(alpha, 255, 0).astype(np.uint8)
    im = Image.merge("LA", (Image.new("L", a.shape[::-1], 0), Image.fromarray(a)))
    im.save(OUT / name, optimize=True)
    print(name, a.shape[1], "x", a.shape[0], (OUT / name).stat().st_size // 1024, "KB")


def clumps(h, w, blur, cut):
    """Soft noise thresholded: blobs rather than single dots."""
    n = Image.fromarray((rng.random((h, w)) * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(blur))
    a = np.asarray(ImageOps.autocontrast(n), dtype=np.float32) / 255
    return a > cut


def textures():
    # Toner speckle: a few dots and small clumps on clean paper.
    s = rng.random((512, 512)) < 0.0012
    s |= clumps(512, 512, 1.2, 0.9) & (rng.random((512, 512)) < 0.5)
    mask(s, "speckle.png")
    # Dropout: solid, with holes and two thin missed lines. Masks display type.
    d = ~clumps(256, 512, 1.6, 0.86)
    d &= rng.random((256, 512)) > 0.006
    for y in (61, 62, 171):
        d[y, :] &= rng.random(512) < 0.25
    mask(d, "dropout.png")
    # The dark band a scanner leaves along an edge: solid, then breaking up.
    e = np.zeros((28, 512), dtype=bool)
    depth = np.asarray(
        Image.fromarray((rng.random((1, 512)) * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(6)),
        dtype=np.float32,
    )[0]
    depth = 8 + (depth - depth.min()) / (np.ptp(depth) + 1e-6) * 9
    for y in range(28):
        e[y, :] = (y < depth) | ((y < depth + 9) & (rng.random(512) < 0.5 * (1 - (y - depth) / 9).clip(0, 1)))
    mask(e, "edge.png")
    # A scan line: a thin streak with gaps.
    k = np.zeros((6, 1024), dtype=bool)
    run = np.repeat(rng.random(64) < 0.7, 16)
    k[2, :] = run & (rng.random(1024) < 0.93)
    k[3, :] = run & (rng.random(1024) < 0.55)
    mask(k, "streak.png")


def wordmark():
    lg = Image.open(LOGO).convert("L")
    ink = lg.crop(ImageOps.invert(lg).getbbox())
    ink = ImageOps.expand(ink, 24, 255).rotate(-0.7, resample=Image.BICUBIC, fillcolor=255)
    a = np.asarray(ink.filter(ImageFilter.GaussianBlur(1.6)), dtype=np.float32)
    a += rng.normal(0, 46, a.shape)  # ragged edges
    black = a < 128
    black &= ~clumps(*a.shape, 1.6, 0.83)  # dropout
    black |= rng.random(a.shape) < 0.0015  # speckle
    for y in (150, 151, 402, 403, 404):  # rows the head missed, shifted
        black[y] = np.roll(black[y], 5) & (rng.random(a.shape[1]) < 0.6)
    mask(black, "wordmark.png")
    clean = lg.convert("RGB")
    clean.resize((180, 180), Image.LANCZOS).save(OUT / "icon.png", optimize=True)
    clean.resize((96, 96), Image.LANCZOS).save(OUT.parent / "favicon.png", optimize=True)


def og(src):
    """The link-preview card, 1200 x 630: the wordmark beside the URGENT cover."""
    card = np.ones((630, 1200), dtype=bool)  # True is white
    mark = np.asarray(Image.open(OUT / "wordmark.png").getchannel("A").resize((520, 367), Image.LANCZOS)) > 128
    card[132:499, 70:590] = ~mark
    cover = halftone(Image.open(src / "01-roll.png").convert("RGB").crop((196, 276, 1124, 788)).resize((500, 276), Image.LANCZOS))
    ground = np.indices((400, 560)).sum(axis=0) % 4 != 0  # a dot screen behind the strip
    card[115:515, 620:1180] = ground
    card[177:453, 650:1150] = cover
    edge = np.asarray(Image.open(OUT / "edge.png").getchannel("A")) > 128
    card[:28, :] &= ~np.tile(edge, (1, 3))[:, :1200]
    card &= ~np.tile(np.asarray(Image.open(OUT / "speckle.png").getchannel("A")) > 128, (2, 3))[:630, :1200]
    Image.fromarray(np.where(card, 255, 0).astype(np.uint8)).convert("1").save(OUT / "og.png", optimize=True)
    print("og.png", (OUT / "og.png").stat().st_size // 1024, "KB")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    src = Path(sys.argv[1])
    OUT.mkdir(parents=True, exist_ok=True)
    capture(src / "01-roll.png", (196, 276, 1124, 788), "cover-urgent.png")
    capture(src / "03-photo-fax.png", (196, 250, 1124, 718), "cover-addressed.png")
    capture(src / "03-photo-fax.png", (196, 1226, 1124, 2519), "photo-fax.png")
    capture(src / "02-printing.png", (0, 1900, 1320, 2760), "printing.png")
    capture(src / "04-compose.png", (0, 186, 1320, 1500), "compose.png", black=165, white=236)
    capture(src / "05-widget.png", (40, 230, 960, 820), "widget.png", black=40, white=235)
    textures()
    wordmark()
    og(src)


main()
