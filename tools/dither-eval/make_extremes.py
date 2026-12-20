"""Build the held-out extreme-tone synthetic set in tools/dither-eval/corpus/extremes/.

    uv run --with numpy --with pillow --with scipy python tools/dither-eval/make_extremes.py

Deterministic (seeded); see extremes.py for the definitions. 8-bit grayscale,
255 = white, darkness d = 1 - lum/255.
  ext-hl-sine-b04-a2.png   256 x 192, d = base + amp * sin(2 pi x / 32), clipped to [0, 1]
  ext-hl-noise-b04-a2.png  smoothed noise, scaled to peak-to-peak ~ 2 x amp (std = amp/2)
  (hl: base 2/4/6 %, sh: base 94/96/98 %; amp 1/2/3 %)
  ext-ramp-hl.png          384 x 128, d = 0..10 % left to right
  ext-ramp-sh.png          384 x 128, d = 90..100 %
"""

from __future__ import annotations

import json
from pathlib import Path

import numpy as np
from PIL import Image
from scipy import ndimage as ndi

HERE = Path(__file__).resolve().parent
OUT = HERE / "corpus" / "extremes"
W, H = 256, 192
PERIOD = 32
BASES = {"hl": (0.02, 0.04, 0.06), "sh": (0.94, 0.96, 0.98)}
AMPS = (0.01, 0.02, 0.03)


def save(name: str, d: np.ndarray, meta: dict, **info) -> None:
    lum = np.clip(np.rint(255 * (1 - np.clip(d, 0, 1))), 0, 255).astype(np.uint8)
    Image.fromarray(lum).save(OUT / f"{name}.png")
    meta["images"][name] = {**info, "shape": list(lum.shape)}


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    for old in OUT.glob("*.png"):
        old.unlink()
    meta = {"images": {}, "period": PERIOD}
    x = np.arange(W)[None, :].repeat(H, 0)
    seed = 0
    for side, bases in BASES.items():
        for base in bases:
            for amp in AMPS:
                tag = f"b{round(base * 100):02d}-a{round(amp * 100)}"
                save(f"ext-{side}-sine-{tag}", base + amp * np.sin(2 * np.pi * x / PERIOD), meta,
                     kind="texture", side=side, pattern="sine", base=base, amp=amp)
                rng = np.random.default_rng(seed)
                seed += 1
                n = ndi.gaussian_filter(rng.standard_normal((H, W)), 3.0, mode="wrap")
                n = n / n.std() * (amp / 2)
                save(f"ext-{side}-noise-{tag}", base + n, meta, kind="texture", side=side, pattern="noise", base=base, amp=amp)
    xr = np.arange(384)[None, :].repeat(128, 0) / 383
    save("ext-ramp-hl", 0.10 * xr, meta, kind="ramp", side="hl", lo=0.0, hi=0.10)
    save("ext-ramp-sh", 0.90 + 0.10 * xr, meta, kind="ramp", side="sh", lo=0.90, hi=1.0)
    (OUT / "meta.json").write_text(json.dumps(meta, indent=1))
    print(len(meta["images"]), "images in", OUT)


if __name__ == "__main__":
    main()
