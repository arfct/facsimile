"""The tone extremes: dead swaths, low-contrast detail near white and black,
step wedges and a ramp.

  uv run --with torch --with numpy --with pillow --with scipy \
      python tools/gpu-dither/extremes.py [--no-fetch] [--sheets] \
      NAME key=value ... -- NAME key=value ...

Inputs it makes in dev/ (x-*.png):
  x-tetons, x-aa-*   Ansel Adams photographs from the US National Archives,
                     public domain, from Wikimedia Commons, 384 wide
  x-hair-*           the dark-haired portraits of faces.py, 384 wide
  x-lowcon           ten 96 x 96 patches at 2, 4, 6, 8, 10 and 90 .. 98 %
                     darkness, each carrying a soft blob texture of +-1.5 %
  x-wedge            steps of 1 % from 0 to 12 % and from 88 to 100 %
  x-ramp             a linear ramp, white to black

Measures:
  dead_w, dead_k   % of the image that lies in a 15 x 15 window with no black
                   dot (no white dot) although the photo has detail there:
                   the deviation of the photo (blurred at sigma 1) over a
                   Gaussian window of sigma 4, taken over the pixels within
                   20 % of that extreme, is above 0.4 % of full scale
  dead_k72         the same for black, counting only holes that stay at least
                   half white when printed with round dots of radius 0.72
  keep_hi, keep_lo x-lowcon: correlation of the print with the texture, both
                   blurred at sigma 4, mean over the five light (dark) patches,
                   for ideal dots / r 0.60 / r 0.72
  wedge            x-wedge: adjacent steps whose printed darkness (r 0.60)
                   fails to rise, of 24, and the printed darkness of the 1 %
                   and 99 % steps
  ramp             x-ramp: reversals of the printed column mean (box of 16
                   columns) larger than 0.2 % of full scale
"""
from __future__ import annotations

import ast
import json
import sys
import urllib.parse
import urllib.request
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import dev  # noqa: E402
import dither as lattice  # noqa: E402

SRC = dev.DEV / "extremes"
UA = {"User-Agent": "facsimile-dither-research/0.1 (https://github.com/arfct/facsimile)"}
PHOTOS = {
    "x-tetons": "Adams The Tetons and the Snake River.jpg",
    "x-aa-e01": "Ansel Adams - National Archives 79-AA-E01.jpg",
    "x-aa-g01": "Ansel Adams - National Archives 79-AA-G01.jpg",
    "x-aa-m01": "Ansel Adams - National Archives 79-AA-M01.jpg",
    "x-aa-q01": "Ansel Adams - National Archives 79-AA-Q01.jpg",
}
HAIR = {"x-hair-jemison": "03.jpg", "x-hair-chawla": "08.jpg", "x-hair-johnson": "06.jpg"}
LEVELS = [0.02, 0.04, 0.06, 0.08, 0.10, 0.90, 0.92, 0.94, 0.96, 0.98]
STEPS = [i / 100 for i in range(13)] + [i / 100 for i in range(88, 101)]


def fetch() -> None:
    SRC.mkdir(parents=True, exist_ok=True)
    api = "https://commons.wikimedia.org/w/api.php?" + urllib.parse.urlencode(
        {"action": "query", "format": "json", "prop": "imageinfo", "iiprop": "url|extmetadata", "iiurlwidth": 1024,
         "titles": "|".join("File:" + n for n in PHOTOS.values())}
    )
    with urllib.request.urlopen(urllib.request.Request(api, headers=UA), timeout=60) as r:
        pages = json.load(r)["query"]["pages"]
    meta = {}
    back = {v: k for k, v in PHOTOS.items()}
    for p in pages.values():
        ii = p["imageinfo"][0]
        name = p["title"][5:]
        meta[name] = {"page": ii["descriptionurl"], "licence": ii["extmetadata"].get("LicenseShortName", {}).get("value")}
        dst = SRC / f"{back[name]}.jpg"
        if not dst.exists():
            with urllib.request.urlopen(urllib.request.Request(ii["thumburl"], headers=UA), timeout=60) as r:
                dst.write_bytes(r.read())
    (SRC / "sources.json").write_text(json.dumps(meta, indent=1))


def texture(n: int, seed: int) -> np.ndarray:
    """Soft blobs, mean 0, peak 1: hashed noise blurred at sigma 4."""
    a = torch.tensor(lattice.hash_noise(n + 32, n + 32, seed), dtype=torch.float64) - 0.5
    b = dev.blur(a, 4.0)[16:-16, 16:-16].numpy()
    b -= b.mean()
    return b / np.abs(b).max()


def make_inputs() -> None:
    for name in PHOTOS:
        dev.scaled(Image.open(SRC / f"{name}.jpg"), 384).save(dev.DEV / f"{name}.png")
    for name, f in HAIR.items():
        p = dev.DEV / "portraits" / f
        if p.exists():
            dev.scaled(Image.open(p), 384).save(dev.DEV / f"{name}.png")
    n = 96
    img = np.zeros((2 * n, 5 * n))
    for i, b in enumerate(LEVELS):
        y, x = divmod(i, 5)
        img[y * n : (y + 1) * n, x * n : (x + 1) * n] = b + 0.015 * texture(n, 11 + i)
    Image.fromarray(np.rint((1 - img.clip(0, 1)) * 255).astype(np.uint8), "L").save(dev.DEV / "x-lowcon.png")
    s = 64
    img = np.zeros((2 * s, 13 * s))
    for i, b in enumerate(STEPS):
        y, x = divmod(i, 13)
        img[y * s : (y + 1) * s, x * s : (x + 1) * s] = b
    Image.fromarray(np.rint((1 - img) * 255).astype(np.uint8), "L").save(dev.DEV / "x-wedge.png")
    ramp = np.tile(np.linspace(0, 1, 576)[None, :], (96, 1))
    Image.fromarray(np.rint((1 - ramp) * 255).astype(np.uint8), "L").save(dev.DEV / "x-ramp.png")


def detail(t: torch.Tensor) -> torch.Tensor:
    """Where the photo has detail among its pixels within 20 % of white."""
    w = (t < 0.2).double()
    b = dev.blur(t, 1.0)
    gw = dev.blur(w, 4.0).clamp_min(1e-9)
    mu = dev.blur(w * b, 4.0) / gw
    var = (dev.blur(w * b * b, 4.0) / gw - mu * mu).clamp_min(0)
    return (var.sqrt() > 0.004) & (w > 0) & (gw > 0.5)


def empty(marks: torch.Tensor, k: int = 15) -> torch.Tensor:
    """True where the k x k window holds no mark."""
    return F.max_pool2d(marks[None, None].double(), k, stride=1, padding=k // 2)[0, 0] == 0


def swaths(lum: np.ndarray, dots: np.ndarray) -> dict:
    t = torch.tensor(1 - lum / 255.0, dtype=torch.float64)
    d = torch.tensor(dots, dtype=torch.float64)
    p72 = dev.printed(dots, 0.72)
    return {
        "dead_w": 100 * float((empty(d) & detail(t)).double().mean()),
        "dead_k": 100 * float((empty(1 - d) & detail(1 - t)).double().mean()),
        "dead_k72": 100 * float((empty((p72 < 0.5).double()) & detail(1 - t)).double().mean()),
        "has_w": 100 * float(detail(t).double().mean()),
        "has_k": 100 * float(detail(1 - t).double().mean()),
    }


def lowcon(lum: np.ndarray, dots: np.ndarray) -> dict:
    t = torch.tensor(1 - lum / 255.0, dtype=torch.float64)
    out = {}
    n, m = 96, 10
    for tag, radius in (("i", 0.0), ("60", 0.60), ("72", 0.72)):
        p = dev.blur(dev.printed(dots, radius), 4.0)
        tb = dev.blur(t, 4.0)
        cs = []
        for i in range(10):
            y, x = divmod(i, 5)
            a = tb[y * n + m : (y + 1) * n - m, x * n + m : (x + 1) * n - m]
            c = p[y * n + m : (y + 1) * n - m, x * n + m : (x + 1) * n - m]
            a, c = a - a.mean(), c - c.mean()
            cs.append(float((a * c).sum() / (a.pow(2).sum() * c.pow(2).sum()).sqrt().clamp_min(1e-12)))
        out[f"keep_hi_{tag}"] = float(np.mean(cs[:5]))
        out[f"keep_lo_{tag}"] = float(np.mean(cs[5:]))
        if tag == "60":
            out["keep_each_60"] = cs
    return out


def wedge(dots: np.ndarray) -> dict:
    s, m = 64, 6
    out = {}
    for tag, radius in (("i", 0.0), ("60", 0.60)):
        p = dev.printed(dots, radius)
        v = []
        for i in range(len(STEPS)):
            y, x = divmod(i, 13)
            v.append(float(p[y * s + m : (y + 1) * s - m, x * s + m : (x + 1) * s - m].mean()))
        flat = sum(1 for a, b in zip(v[:12], v[1:13]) if b <= a) + sum(1 for a, b in zip(v[13:25], v[14:26]) if b <= a)
        out[f"wedge_flat_{tag}"] = flat
        out[f"wedge_{tag}"] = v
    return out


def ramp(dots: np.ndarray) -> dict:
    p = dev.printed(dots, 0.60).mean(0)
    box = F.avg_pool1d(p[None, None], 16, stride=1)[0, 0]
    d = box[1:] - box[:-1]
    run, worst, back = 0.0, 0.0, 0
    for v in d.tolist():
        run = min(0.0, run + v) if v < 0 or run < 0 else 0.0
        if v >= 0 and run < 0:
            run = min(0.0, run + v)
        worst = min(worst, run)
    peak = torch.cummax(box, 0).values
    return {"ramp_drop": 100 * float((peak - box).max()), "ramp_rev": int(((peak - box) > 0.002).sum())}


def crops_sheet(name: str, lum: np.ndarray, results: dict, boxes: list, scale: int = 4) -> None:
    """Rows: crops. Columns: the photo, then each method as dots."""
    size = 96
    cols = [("photo", np.rint(lum).astype(np.uint8))] + [(k, ((1 - v) * 255).astype(np.uint8)) for k, v in results.items()]
    gap, top = 8, 22
    from PIL import ImageDraw

    img = Image.new("L", (len(cols) * (size * scale + gap) + gap, len(boxes) * (size * scale + gap) + top), 255)
    d = ImageDraw.Draw(img)
    for c, (label, a) in enumerate(cols):
        d.text((gap + c * (size * scale + gap), 4), label, font=dev.font(14), fill=0)
        for r, (x, y) in enumerate(boxes):
            tile = Image.fromarray(a[y : y + size, x : x + size], "L").resize((size * scale, size * scale), Image.Resampling.NEAREST)
            img.paste(tile, (gap + c * (size * scale + gap), top + r * (size * scale + gap)))
    img.save(dev.OUT / f"{name}.png", optimize=True)


def pick_crops(lum: np.ndarray) -> list:
    """The 96 x 96 windows with the most highlight detail and the most
    shadow detail."""
    t = torch.tensor(1 - lum / 255.0, dtype=torch.float64)
    out = []
    for mask in (detail(t), detail(1 - t)):
        score = F.avg_pool2d(mask.double()[None, None], 96, stride=8)[0, 0]
        if float(score.max()) < 0.2:
            continue
        i = int(score.argmax())
        y, x = divmod(i, score.shape[1])
        out.append((x * 8, y * 8))
    return out


def main() -> None:
    args = sys.argv[1:]
    sheets = "--sheets" in args
    if "--no-fetch" not in args:
        fetch()
        make_inputs()
    args = [a for a in args if not a.startswith("--") or a == "--"]
    groups, cur = [], []
    for a in args:
        if a == "--":
            groups.append(cur)
            cur = []
        else:
            cur.append(a)
    if cur:
        groups.append(cur)
    runs = {m: (lambda lum, m=m: dev.baseline(m, lum)[0]) for m in ("atkinson", "dbs")}
    for g in groups:
        params = lattice.Params()
        for kv in g[1:]:
            k, v = kv.split("=", 1)
            assert hasattr(params, k), k
            setattr(params, k, ast.literal_eval(v))
        engine = lattice.Lattice(params)
        runs[g[0]] = lambda lum, e=engine: e.run(lum.astype(np.float32))
    names = sorted(p.stem for p in dev.DEV.glob("x-*.png")) + ["bath-384", "astronaut-576", "camera-384"]
    table = {m: {} for m in runs}
    dev.OUT.mkdir(exist_ok=True)
    for name in names:
        lum = np.asarray(Image.open(dev.DEV / f"{name}.png").convert("L"), dtype=np.float64)
        res = {m: run(lum) for m, run in runs.items()}
        for m, dots in res.items():
            if name == "x-lowcon":
                table[m].update(lowcon(lum, dots))
            elif name == "x-wedge":
                table[m].update(wedge(dots))
            elif name == "x-ramp":
                table[m].update(ramp(dots))
            else:
                table[m].setdefault("photos", {})[name] = swaths(lum, dots)
        if sheets:
            if name in ("x-lowcon", "x-wedge", "x-ramp"):
                dev.sheet(name, lum, res, 2)
            else:
                dev.sheet(name, lum, res, 2)
                boxes = pick_crops(lum)
                if boxes:
                    crops_sheet(f"{name}-extremes", lum, res, boxes)
    for m, row in table.items():
        ph = row["photos"]
        for k in ("dead_w", "dead_k", "dead_k72", "has_w", "has_k"):
            row[k] = float(np.mean([v[k] for v in ph.values()]))
    print(f"{'':16s}  dead_w  dead_k dead_k72 | keep_hi i/60/72      keep_lo i/60/72      | wedge flat i/60  1%    99%  | ramp rev drop%")
    for m, r in table.items():
        print(
            f"{m:16s} {r['dead_w']:7.3f} {r['dead_k']:7.3f} {r['dead_k72']:7.3f}  | "
            f"{r['keep_hi_i']:.3f} {r['keep_hi_60']:.3f} {r['keep_hi_72']:.3f}    {r['keep_lo_i']:.3f} {r['keep_lo_60']:.3f} {r['keep_lo_72']:.3f}    | "
            f"{r['wedge_flat_i']:2d} {r['wedge_flat_60']:2d}  {r['wedge_60'][1]:.4f} {r['wedge_60'][24]:.4f} | {r['ramp_rev']:4d} {r['ramp_drop']:.3f}"
        )
    print("detail present: highlights %.2f %% of the image, shadows %.2f %%" % (table["atkinson"]["has_w"], table["atkinson"]["has_k"]))
    for name in table["atkinson"]["photos"]:
        print(f"  {name:16s} " + "  ".join(f"{m}: {table[m]['photos'][name]['dead_w']:.2f}/{table[m]['photos'][name]['dead_k']:.2f}/{table[m]['photos'][name]['dead_k72']:.2f}" for m in table))
    old = {}
    f = dev.OUT / "extremes.json"
    if f.exists():
        old = json.loads(f.read_text())
    old.update(table)
    f.write_text(json.dumps(old, indent=1))


if __name__ == "__main__":
    main()
