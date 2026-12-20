"""Parameter experiments for Lattice. Not part of the method.

    uv run --with torch --with numpy --with pillow python tools/gpu-dither/exp.py \
        'label: key=value, key=value' 'label2: ...' [--images a,b] [--save]

Each argument is one configuration of dither.Params. Prints, per configuration,
the mean over the images of dev.py's measurements. Values are Python literals.
"""

import ast
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import dev  # noqa: E402
import dither as lattice  # noqa: E402

KEYS = ["hvs1.5_ideal", "hvs1.5_gain60", "hvs1.5_gain72", "mean_ideal", "mean_gain60", "tone_gain60",
        "ssim_ideal", "ssim_gain60", "edge_corr_gain60", "lone_white_pct", "lone_black_pct"]


def main() -> None:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    images = ["bath-384", "astronaut-576", "cat-384", "text", "flats"]
    save = "--save" in sys.argv
    for a in sys.argv[1:]:
        if a.startswith("--images="):
            images = a.split("=", 1)[1].split(",")
    print("config".ljust(22) + " ".join(k[:13].rjust(13) for k in KEYS + ["E", "ms", "aniso", "low"]))
    for arg in args:
        label, _, body = arg.partition(":")
        if label.strip() in ("atkinson", "dbs"):  # the repo's methods, for reference
            rows, extra = [], {}
            for name in images:
                lum = np.asarray(Image.open(dev.DEV / f"{name}.png").convert("L"), dtype=np.float64)
                dots, _ = dev.baseline(label.strip(), lum)
                rows.append(dev.measure(lum, dots))
                if name == "flats":
                    extra = dev.texture(dots)
            mean = {k: float(np.mean([r[k] for r in rows])) for k in KEYS}
            print(label.strip().ljust(22) + " ".join(f"{mean[k]:13.3f}" for k in KEYS)
                  + f" {0:13.1f} {0:13.0f} {extra.get('tex_aniso_mean', 0):13.3f} {extra.get('tex_low_mean', 0):13.3f}")
            continue
        p = lattice.Params()
        if body.strip():
            for k, v in ast.literal_eval("dict(" + body + ")" if False else "{" + ",".join(
                f"'{kv.split('=', 1)[0].strip()}':{kv.split('=', 1)[1]}" for kv in body.split(";") if kv.strip()) + "}").items():
                assert hasattr(p, k), k
                setattr(p, k, v)
        eng = lattice.Lattice(p)
        eng.run(np.full((32, 32), 128, dtype=np.float32))
        rows, extra = [], {}
        ms = 0.0
        energy = 0.0
        for name in images:
            lum = np.asarray(Image.open(dev.DEV / f"{name}.png").convert("L"), dtype=np.float64)
            lattice.sync(eng.dev)
            t0 = time.perf_counter()
            st = {}
            dots = eng.run(lum.astype(np.float32), st)
            lattice.sync(eng.dev)
            ms += 1000 * (time.perf_counter() - t0)
            energy += st["energy"]
            rows.append(dev.measure(lum, dots))
            if name == "flats":
                extra = dev.texture(dots)
            if save:
                Image.fromarray(((1 - dots) * 255).astype(np.uint8), "L").save(dev.OUT / f"exp-{label.strip()}-{name}.png")
        mean = {k: float(np.mean([r[k] for r in rows])) for k in KEYS}
        print(label.strip()[:21].ljust(22) + " ".join(f"{mean[k]:13.3f}" for k in KEYS)
              + f" {energy:13.1f} {ms / len(images):13.0f} {extra.get('tex_aniso_mean', 0):13.3f} {extra.get('tex_low_mean', 0):13.3f}")


if __name__ == "__main__":
    main()
