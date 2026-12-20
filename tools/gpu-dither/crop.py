"""Crops the same box from a dev image and each method's dots, side by side,
enlarged, so textures can be compared dot by dot.

    uv run --with pillow python tools/gpu-dither/crop.py NAME X0 Y0 X1 Y1 [SCALE] [OUT.png]

Order, left to right: photo, atkinson, dbs, lattice.
"""

import sys
from pathlib import Path

from PIL import Image

HERE = Path(__file__).resolve().parent


def main() -> None:
    name = sys.argv[1]
    box = tuple(int(v) for v in sys.argv[2:6])
    scale = int(sys.argv[6]) if len(sys.argv) > 6 else 4
    out = Path(sys.argv[7]) if len(sys.argv) > 7 else HERE / "out" / f"crop-{name}.png"
    ims = [Image.open(HERE / "dev" / f"{name}.png").convert("L").crop(box)]
    for m in ("atkinson", "dbs", "lattice"):
        ims.append(Image.open(HERE / "out" / f"{name}-{m}.png").convert("L").crop(box))
    w, h = ims[0].size
    sheet = Image.new("L", (len(ims) * (w * scale + 8) - 8, h * scale), 128)
    for i, im in enumerate(ims):
        sheet.paste(im.resize((w * scale, h * scale), Image.Resampling.NEAREST), (i * (w * scale + 8), 0))
    sheet.save(out)
    print(out)


if __name__ == "__main__":
    main()
