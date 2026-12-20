"""Low-resolution faces: development inputs, measurements and sheets.

    uv run --with torch --with numpy --with pillow --with opencv-python-headless \
        python tools/gpu-dither/faces.py [--no-fetch] [--tag NAME] [key=value ...]

Fetches ten public-domain portraits from Wikimedia Commons, finds each face on
the full-size photo with YuNet (OpenCV Zoo, MIT licence), and builds three
384-wide frames, dev/faces-24.png, faces-40.png and faces-64.png: the ten
portraits tiled with the face 24, 40 and 64 dots wide. Then dithers each with
Atkinson, DBS and Lattice, measures the face regions, and writes sheets.

key=value pairs override Lattice's Params, for experiments.
"""

from __future__ import annotations

import ast
import json
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

import numpy as np
import torch
from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import dev  # noqa: E402
import dither as lattice  # noqa: E402

SRC = dev.DEV / "portraits"
UA = {"User-Agent": "facsimile-dither-research/0.1 (https://github.com/arfct/facsimile)"}
MODEL_URL = "https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_detection_yunet/face_detection_yunet_2023mar.onnx"
# Wikimedia Commons file names. All are marked public domain there.
PORTRAITS = [
    "Lange-MigrantMother02.jpg",
    "Einstein 1921 by F Schmutzer - restoration.jpg",
    "Sally Ride (1984).jpg",
    "Mae Carol Jemison.jpg",
    "Abraham Lincoln O-77 matte collodion print.jpg",
    "Frederick Douglass (circa 1879).jpg",
    "Katherine Johnson 1983.jpg",
    "Neil Armstrong pose.jpg",
    "Kalpana Chawla, NASA photo portrait in orange suit.jpg",
    "Ellison Shoji Onizuka (NASA).jpg",
]
# Face width in dots -> tiles per row of the 384-wide frame.
SIZES = {24: 5, 40: 3, 64: 2}


def get(url: str, dst: Path) -> None:
    if dst.exists() and dst.stat().st_size > 0:
        return
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=60) as r:
        dst.write_bytes(r.read())
    time.sleep(1.0)


def detector(size: tuple):
    import cv2

    model = SRC / "yunet.onnx"
    get(MODEL_URL, model)
    return cv2.FaceDetectorYN.create(str(model), "", size, 0.6, 0.3, 50)


def detect(rgb: np.ndarray):
    """The largest face: (x, y, w, h, five landmarks as [[x, y] * 5]) or None.
    Landmarks: right eye, left eye, nose tip, right and left mouth corner."""
    h, w = rgb.shape[:2]
    _, faces = detector((w, h)).detect(np.ascontiguousarray(rgb[:, :, ::-1]))
    if faces is None or len(faces) == 0:
        return None
    f = max(faces, key=lambda f: f[2] * f[3])
    return float(f[0]), float(f[1]), float(f[2]), float(f[3]), np.array(f[4:14], dtype=np.float64).reshape(5, 2)


def fetch() -> None:
    SRC.mkdir(parents=True, exist_ok=True)
    api = "https://commons.wikimedia.org/w/api.php?" + urllib.parse.urlencode(
        {"action": "query", "format": "json", "prop": "imageinfo", "iiprop": "url|extmetadata", "iiurlwidth": 1024,
         "titles": "|".join("File:" + n for n in PORTRAITS)}
    )
    with urllib.request.urlopen(urllib.request.Request(api, headers=UA), timeout=60) as r:
        pages = json.load(r)["query"]["pages"]
    meta = {}
    for p in pages.values():
        ii = p["imageinfo"][0]
        name = p["title"][5:]
        meta[name] = {"page": ii["descriptionurl"], "licence": ii["extmetadata"].get("LicenseShortName", {}).get("value")}
        get(ii["thumburl"], SRC / f"{PORTRAITS.index(name):02d}.jpg")
    (SRC / "sources.json").write_text(json.dumps(meta, indent=1))


def make_inputs() -> None:
    found = []
    for i in range(len(PORTRAITS)):
        rgb = np.asarray(Image.open(SRC / f"{i:02d}.jpg").convert("RGB"))
        f = detect(rgb)
        if f is None:
            print(f"no face found in {PORTRAITS[i]}")
            continue
        found.append((rgb, f))
    truth = {}
    for face_w, per_row in SIZES.items():
        tw = 384 // per_row
        th = int(tw * 1.25)
        rows = -(-len(found) // per_row)
        frame = np.full((rows * th, 384), 255.0)
        boxes = []
        for n, (rgb, (x, y, w, h, marks)) in enumerate(found):
            s = face_w / w
            img = Image.fromarray(rgb)
            small = img.resize((max(1, round(img.width * s)), max(1, round(img.height * s))), Image.Resampling.LANCZOS)
            lum = dev.luminance(small)
            cx, cy = (x + w / 2) * s, (y + h / 2) * s
            x0, y0 = round(cx - tw / 2), round(cy - th * 0.5)
            ys = np.clip(np.arange(y0, y0 + th), 0, lum.shape[0] - 1)
            xs = np.clip(np.arange(x0, x0 + tw), 0, lum.shape[1] - 1)
            ty, tx = (n // per_row) * th, (n % per_row) * tw
            frame[ty : ty + th, tx : tx + tw] = lum[np.ix_(ys, xs)]
            boxes.append({"box": [x * s - x0 + tx, y * s - y0 + ty, w * s, h * s],
                          "marks": (marks * s - [x0, y0] + [tx, ty]).tolist()})
        Image.fromarray(np.rint(frame).astype(np.uint8), "L").save(dev.DEV / f"faces-{face_w}.png")
        truth[str(face_w)] = boxes
    (dev.DEV / "faces.json").write_text(json.dumps(truth, indent=1))


def band(a: torch.Tensor, lo: float, hi: float) -> torch.Tensor:
    return dev.blur(a, lo) - dev.blur(a, hi)


def measure(lum: np.ndarray, dots: np.ndarray, boxes: list, face_w: int) -> dict:
    """Over the face boxes. feature_corr: correlation of the print with the
    photo in the band that holds the features (Gaussians at 1/24 and 1/6 of
    the face width). found: the share of faces YuNet finds again in the
    simulated print. mark_err: the mean distance of the five landmarks it
    reports from those found on the full-size photo, as % of the face width."""
    t = torch.tensor(1 - lum / 255.0, dtype=torch.float64)
    out = {}
    lo, hi = face_w / 24.0, face_w / 6.0
    tb = band(t, lo, hi)
    mask = torch.zeros_like(t, dtype=torch.bool)
    for b in boxes:
        x, y, w, h = [int(round(v)) for v in b["box"]]
        mask[max(0, y) : y + h, max(0, x) : x + w] = True
    for tag, radius in (("ideal", 0.0), ("gain60", 0.60)):
        p = dev.printed(dots, radius)
        pb = band(p, lo, hi)
        a, c = tb[mask] - tb[mask].mean(), pb[mask] - pb[mask].mean()
        out[f"feature_corr_{tag}"] = float((a * c).sum() / (a.pow(2).sum() * c.pow(2).sum()).sqrt())
        out[f"feature_rms_{tag}"] = 100 * float((pb - tb)[mask].pow(2).mean().sqrt())
    # Does a face detector still read the print? The print as the eye gets it
    # (round dots, radius 0.60, blurred at sigma 1 dot), each face enlarged.
    import cv2

    soft = dev.blur(dev.printed(dots, 0.60), 1.0).numpy()
    grey = np.rint((1 - soft) * 255).clip(0, 255).astype(np.uint8)
    hits, errs = 0, []
    for b in boxes:
        x, y, w, h = b["box"]
        m = 0.6 * w
        x0, y0 = int(max(0, x - m)), int(max(0, y - m))
        x1, y1 = int(min(grey.shape[1], x + w + m)), int(min(grey.shape[0], y + h + m))
        k = 320.0 / (x1 - x0)
        crop = cv2.resize(grey[y0:y1, x0:x1], None, fx=k, fy=k, interpolation=cv2.INTER_CUBIC)
        f = detect(np.repeat(crop[:, :, None], 3, axis=2))
        if f is None:
            continue
        hits += 1
        marks = f[4] / k + [x0, y0]
        errs.append(float(np.linalg.norm(marks - np.array(b["marks"]), axis=1).mean() / w * 100))
    out["found"] = hits / len(boxes)
    out["mark_err"] = float(np.mean(errs)) if errs else float("nan")
    return out


def sheet(name: str, lum: np.ndarray, results: dict, scale: int) -> None:
    """Photo | each method, as dots and as a simulated print, stacked."""
    h, w = lum.shape
    gap, top = 10, 24
    cols = ["photo"] + list(results)
    img = Image.new("L", (len(cols) * (w * scale + gap) + gap, 2 * (h * scale + top) + gap), 255)
    d = ImageDraw.Draw(img)
    for row in range(2):
        for i, label in enumerate(cols):
            x, y = gap + i * (w * scale + gap), row * (h * scale + top)
            if i == 0:
                a = np.rint(lum).astype(np.uint8)
                tile = Image.fromarray(a, "L").resize((w * scale, h * scale), Image.Resampling.NEAREST)
                text = "photo"
            elif row == 0:
                a = ((1 - results[label]) * 255).astype(np.uint8)
                tile = Image.fromarray(a, "L").resize((w * scale, h * scale), Image.Resampling.NEAREST)
                text = f"{label}, dots"
            else:
                tile = Image.fromarray(dev.proof(results[label], dev.PROOF_RADIUS, scale), "L")
                text = f"{label}, simulated print (dot radius {dev.PROOF_RADIUS})"
            d.text((x, y + 4), text, font=dev.font(14), fill=0)
            img.paste(tile, (x, y + top))
    img.save(dev.OUT / f"{name}.png", optimize=True)


def closeup(name: str, lum: np.ndarray, results: dict, boxes: list, face_w: int) -> None:
    """Each face enlarged, one row per method: the photo, then the dots."""
    scale = {24: 6, 40: 4, 64: 3}[face_w]
    m = int(face_w * 0.45)
    cw, ch = face_w + 2 * m, int(face_w * 1.3) + 2 * m
    rows = [("photo", np.rint(lum).astype(np.uint8))] + [(k, ((1 - v) * 255).astype(np.uint8)) for k, v in results.items()]
    left, gap = 130, 6
    img = Image.new("L", (left + len(boxes) * (cw * scale + gap), len(rows) * (ch * scale + gap)), 255)
    d = ImageDraw.Draw(img)
    for r, (label, a) in enumerate(rows):
        d.text((4, r * (ch * scale + gap) + 8), label, font=dev.font(14), fill=0)
        for c, b in enumerate(boxes):
            x0, y0 = int(b["box"][0] - m), int(b["box"][1] - m)
            ys = np.clip(np.arange(y0, y0 + ch), 0, a.shape[0] - 1)
            xs = np.clip(np.arange(x0, x0 + cw), 0, a.shape[1] - 1)
            tile = Image.fromarray(a[np.ix_(ys, xs)], "L").resize((cw * scale, ch * scale), Image.Resampling.NEAREST)
            img.paste(tile, (left + c * (cw * scale + gap), r * (ch * scale + gap)))
    img.save(dev.OUT / f"{name}.png", optimize=True)


def crops(lum: np.ndarray, boxes: list, face_w: int) -> list:
    """Each face as its own small image: (lum, box) with the face in the
    middle of a frame twice its width."""
    out = []
    cw, ch = 2 * face_w, int(2.5 * face_w)
    for b in boxes:
        x, y, w, h = b["box"]
        x0 = int(np.clip(round(x + w / 2 - cw / 2), 0, lum.shape[1] - cw))
        y0 = int(np.clip(round(y + h / 2 - ch / 2), 0, lum.shape[0] - ch))
        marks = (np.array(b["marks"]) - [x0, y0]).tolist()
        out.append((lum[y0 : y0 + ch, x0 : x0 + cw].copy(), {"box": [x - x0, y - y0, w, h], "marks": marks}))
    return out


def mean_rows(rows: list) -> dict:
    out = {}
    for k in rows[0]:
        v = [r[k] for r in rows if not np.isnan(r[k])]
        out[k] = float(np.mean(v)) if v else float("nan")
    return out


def main() -> None:
    args = sys.argv[1:]
    params = lattice.Params()
    tag = "lattice"
    for i, a in enumerate(args):
        if a == "--tag":
            tag = args[i + 1]
        elif "=" in a:
            k, v = a.split("=", 1)
            assert hasattr(params, k), k
            setattr(params, k, ast.literal_eval(v))
    quick = "--quick" in args
    dev.OUT.mkdir(exist_ok=True)
    if "--no-fetch" not in args:
        fetch()
        make_inputs()
    truth = json.loads((dev.DEV / "faces.json").read_text())
    engine = lattice.Lattice(params)
    engine.run(np.full((32, 32), 128, dtype=np.float32))

    def run_all(lum: np.ndarray, boxes: list) -> tuple[dict, int]:
        """Every method on one image. Lattice twice: on the photo alone, and
        with the boxes YuNet finds on this image, as dither.py would get."""
        res = {}
        if not quick:
            for m in ("atkinson", "dbs"):
                res[m], _ = dev.baseline(m, lum)
        res[tag] = engine.run(lum.astype(np.float32))
        found, _ = lattice.find_faces(lum, None, "auto")
        res[tag + "+faces"] = engine.run(lum.astype(np.float32), faces=found)
        hits = 0
        for b in boxes:
            bx, by, bw, bh = b["box"]
            hits += any(abs(h[0] + h[2] / 2 - bx - bw / 2) < bw / 3 and abs(h[1] + h[3] / 2 - by - bh / 2) < bw / 3 for h in found)
        return res, hits

    table = {}
    for face_w in SIZES:
        name = f"faces-{face_w}"
        boxes = truth[str(face_w)]
        lum = np.asarray(Image.open(dev.DEV / f"{name}.png").convert("L"), dtype=np.float64)
        results, hits = run_all(lum, boxes)
        table[name] = {m: measure(lum, dots, boxes, face_w) for m, dots in results.items()}
        table[name]["detector_hits"] = [hits, len(boxes)]
        if not quick:
            sheet(f"{name}-compare", lum, results, {24: 4, 40: 3, 64: 2}[face_w])
            closeup(f"{name}-closeup", lum, results, boxes, face_w)

        # The same faces as close crops, each dithered as its own image.
        cname = f"facecrops-{face_w}"
        per, chits, tiles = {}, 0, {}
        cs = crops(lum, boxes, face_w)
        for clum, cbox in cs:
            res, h = run_all(clum, [cbox])
            chits += h
            for m, dots in res.items():
                per.setdefault(m, []).append(measure(clum, dots, [cbox], face_w))
                tiles.setdefault(m, []).append(dots)
        table[cname] = {m: mean_rows(rows) for m, rows in per.items()}
        table[cname]["detector_hits"] = [chits, len(boxes)]
        if not quick:
            strip = lambda arrs: np.concatenate(arrs, axis=1)
            sheet(f"{cname}-compare", strip([c[0] for c in cs]), {m: strip(t) for m, t in tiles.items()}, {24: 3, 40: 2, 64: 1}[face_w])
        for n in (name, cname):
            print(f"{n}: detector found {table[n]['detector_hits'][0]} of {table[n]['detector_hits'][1]} faces in the input")
            for m, row in table[n].items():
                if m != "detector_hits":
                    print(f"  {m:16s} " + "  ".join(f"{k} {v:.3f}" for k, v in row.items()))
    if not quick:
        (dev.OUT / "faces-metrics.json").write_text(json.dumps(table, indent=1))


if __name__ == "__main__":
    main()
