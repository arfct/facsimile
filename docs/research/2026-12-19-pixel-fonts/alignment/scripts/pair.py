# Before and after, side by side: each render thresholded to 1-bit, enlarged
# 2x by nearest neighbour; the after column carries a red guide at content x
# on forms with a content column (red only on white dots).
#   python pair.py <before run dir> <after run dir> <out dir>
import math
import sys
from pathlib import Path

import numpy as np
from PIL import Image

FORMS = [
    "standard", "banner", "urgent", "light", "addressed", "count", "inverse",
    "attention", "poster", "stamp", "routing", "phone", "plain",
]
# Label column in board dots for forms that use the content column.
LABEL_COL = {"standard": 64, "urgent": 64, "light": 64, "addressed": 64, "count": 112,
             "inverse": 64, "poster": 64, "stamp": 64}
HEADS = [384, 576]
SCALE = 2
GAP = 24


def css_round(v):
    # CSS round() to the nearest whole pixel, ties toward +infinity.
    return math.floor(v + 0.5)


def content_x(form, dots):
    d = dots / 384
    return css_round(8 * d) + css_round(LABEL_COL[form] * d)


def onebit(path):
    a = np.asarray(Image.open(path).convert("L"))
    return a >= 128


def main():
    before, after, out = (Path(p) for p in sys.argv[1:4])
    out.mkdir(parents=True, exist_ok=True)
    for dots in HEADS:
        for form in FORMS:
            b = onebit(before / f"{dots}-{form}.png")
            a = onebit(after / f"{dots}-{form}.png")
            h = max(b.shape[0], a.shape[0])
            w = b.shape[1]
            canvas = np.full((h * SCALE, (w * 2) * SCALE + GAP, 3), 255, np.uint8)
            for i, img in enumerate((b, a)):
                rgb = np.where(img[..., None], 255, 0).astype(np.uint8).repeat(3, 2)
                if i == 1 and form in LABEL_COL:
                    x = content_x(form, dots)
                    col = rgb[:, x]
                    white = img[:, x]
                    col[white] = (230, 0, 0)
                    rgb[:, x] = col
                big = rgb.repeat(SCALE, 0).repeat(SCALE, 1)
                if i == 1:
                    (out / "after").mkdir(exist_ok=True)
                    Image.fromarray(big).save(out / "after" / f"{dots}-{form}.png")
                x0 = i * (w * SCALE + GAP)
                canvas[: big.shape[0], x0 : x0 + big.shape[1]] = big
            canvas[:, w * SCALE : w * SCALE + GAP] = (200, 200, 200)
            Image.fromarray(canvas).save(out / f"{dots}-{form}.png")
    print("wrote", len(HEADS) * len(FORMS), "pairs to", out)


if __name__ == "__main__":
    main()
