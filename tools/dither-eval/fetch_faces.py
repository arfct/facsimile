"""Build the held-out low-resolution FACE corpus in tools/dither-eval/corpus/faces/.

    uv run --with numpy --with pillow --with scipy --with mediapipe python tools/dither-eval/fetch_faces.py

Sources: faces_manifest.json (committed): Wikimedia Commons portraits under
public-domain / CC0 / CC BY / CC BY-SA licences. For each file this script
asks the Commons API for the current licence, author and URL, refuses a file
whose licence no longer matches the manifest, downloads it (the 1920-px
rendition when the original is larger) to corpus/faces/raw/, and writes
corpus/faces/manifest.json with source URL, licence, author and sha256.

Ground truth: MediaPipe Face Landmarker (478 points, Apache-2.0, model
face_landmarker.task float16 v1, downloaded to corpus/models/) is run on the
full-resolution photo. Face width = distance between landmarks 234 and 454
(cheek to cheek at the ear line).

Renderings, for each face width N in 24, 40, 64 dots:
  <id>-<NN>-crop.png   close crop, 1.75 N x 2.25 N dots, face centred (shifted
                       to stay inside the photo when needed)
  <id>-<NN>-frame.png  the photo placed in a 384 x 288 frame, face centred;
                       frame outside the photo is paper white (255)
Pipeline as the rest of the corpus (fetch_corpus.lum_of / render.js): PIL
Lanczos resampling of RGB straight to dot resolution (here of an exact source
box, so landmarks map exactly), then lum = 0.2126 R + 0.7152 G + 0.0722 B on
sRGB code values, rounded to 8 bits. meta.json holds every landmark in dot
coordinates, the detector window and the inter-ocular distance.
"""

from __future__ import annotations

import hashlib
import html
import io
import json
import math
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import faces as FA  # noqa: E402

OUT = HERE / "corpus" / "faces"
RAW = OUT / "raw"
UA = {"User-Agent": "facsimile-dither-eval/1.0 (https://github.com/arfct/facsimile; research test corpus)"}
API = "https://commons.wikimedia.org/w/api.php"
MAX_W = 1920


def get(url: str, tries: int = 6) -> bytes:
    for i in range(tries):
        try:
            return urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=120).read()
        except urllib.error.HTTPError as e:
            if e.code in (429, 503) and i < tries - 1:
                time.sleep(10 * (i + 1))
                continue
            raise


def strip(s: str) -> str:
    return html.unescape(re.sub(r"<[^>]+>", "", s or "")).strip()


def commons_info(title: str) -> dict:
    q = {"action": "query", "titles": title, "prop": "imageinfo", "iiprop": "url|size|extmetadata|sha1",
         "iiurlwidth": MAX_W, "format": "json", "formatversion": "2"}
    p = json.loads(get(API + "?" + urllib.parse.urlencode(q)))["query"]["pages"][0]
    ii = p["imageinfo"][0]
    em = ii.get("extmetadata", {})
    v = lambda k: strip(em.get(k, {}).get("value", ""))
    use = ii["url"] if ii["width"] <= MAX_W else ii.get("thumburl", ii["url"])
    return {"page": ii["descriptionurl"], "original_url": ii["url"], "download_url": use,
            "original_size": [ii["width"], ii["height"]], "licence": v("LicenseShortName"),
            "licence_url": v("LicenseUrl"), "author": v("Artist")[:200], "credit": v("Credit")[:200]}


def lum_box(img: Image.Image, ox: float, oy: float, S: float, Wd: int, Hd: int) -> np.ndarray:
    """Dot (X, Y) <- source (ox + X S, oy + Y S). Dots outside the photo are white."""
    W, H = img.size
    X0, Y0 = max(0, math.ceil(-ox / S - 1e-9)), max(0, math.ceil(-oy / S - 1e-9))
    X1, Y1 = min(Wd, math.floor((W - ox) / S + 1e-9)), min(Hd, math.floor((H - oy) / S + 1e-9))
    out = np.full((Hd, Wd), 255, np.uint8)
    if X1 > X0 and Y1 > Y0:
        box = (ox + X0 * S, oy + Y0 * S, ox + X1 * S, oy + Y1 * S)
        a = np.asarray(img.resize((X1 - X0, Y1 - Y0), Image.LANCZOS, box=box), dtype=np.float64)
        lum = 0.2126 * a[..., 0] + 0.7152 * a[..., 1] + 0.0722 * a[..., 2]
        out[Y0:Y1, X0:X1] = np.clip(np.rint(lum), 0, 255).astype(np.uint8)
    return out


def ground_truth(img: Image.Image) -> np.ndarray | None:
    a = np.asarray(img)
    lm = FA.detect(a, num_faces=3)
    if lm is None:  # face fills the photo: give the detector some border
        p = max(a.shape[:2]) // 3
        lm = FA.detect(np.pad(a, ((p, p), (p, p), (0, 0)), mode="edge"), num_faces=3)
        if lm is not None:
            lm = lm - p
    return lm


def main() -> None:
    man = json.loads((HERE / "faces_manifest.json").read_text())["faces"]
    RAW.mkdir(parents=True, exist_ok=True)
    FA.MODEL.parent.mkdir(parents=True, exist_ok=True)
    if not FA.MODEL.exists():
        print("fetch", FA.MODEL_URL, file=sys.stderr)
        FA.MODEL.write_bytes(get(FA.MODEL_URL))
    for old in OUT.glob("*.png"):
        old.unlink()
    meta = {"detector": {"name": "MediaPipe Face Landmarker", "model_url": FA.MODEL_URL,
                         "model_sha256": hashlib.sha256(FA.MODEL.read_bytes()).hexdigest(), "licence": "Apache-2.0"},
            "sizes": list(FA.SIZES), "images": {}, "faces": {}, "skipped": {}}
    conn = FA.connections()
    meta["connections"] = {k: v for k, v in conn.items()}
    for f in man:
        fid = f["id"]
        cache = RAW / f"{fid}.json"
        if cache.exists():
            info = json.loads(cache.read_text())
        else:
            info = commons_info(f["title"])
            time.sleep(1.0)
            cache.write_text(json.dumps(info, indent=1))
        if info["licence"].lower() != f["licence"].lower():
            meta["skipped"][fid] = f"licence now {info['licence']!r}, manifest says {f['licence']!r}"
            print("SKIP", fid, meta["skipped"][fid], file=sys.stderr)
            continue
        raw = RAW / f"{fid}.img"
        if not raw.exists():
            print("fetch", info["download_url"], file=sys.stderr)
            raw.write_bytes(get(info["download_url"]))
            time.sleep(1.0)
        img = ImageOps.exif_transpose(Image.open(raw)).convert("RGB")
        lm = ground_truth(img)
        if lm is None:
            meta["skipped"][fid] = "no face found by the detector on the original"
            print("SKIP", fid, meta["skipped"][fid], file=sys.stderr)
            continue
        fw = float(np.hypot(*(lm[234] - lm[454])))
        c = lm[[10, 152, 234, 454]].mean(0)
        meta["faces"][fid] = {**f, **info, "sha256": hashlib.sha256(raw.read_bytes()).hexdigest(),
                              "used_size": list(img.size), "face_width_px": fw, "face_centre_px": c.tolist()}
        for N in FA.SIZES:
            S = fw / N
            cw, ch = round(FA.CROP_W * N), round(FA.CROP_H * N)
            W, H = img.size
            ox = min(max(c[0] - cw / 2 * S, 0.0), max(W - cw * S, 0.0)) if cw * S <= W else c[0] - cw / 2 * S
            oy = min(max(c[1] - ch / 2 * S, 0.0), max(H - ch * S, 0.0)) if ch * S <= H else c[1] - ch / 2 * S
            fx, fy = FA.FRAME
            places = {"crop": (ox, oy, cw, ch), "frame": (c[0] - fx / 2 * S, c[1] - fy / 2 * S, fx, fy)}
            for pl, (px, py, Wd, Hd) in places.items():
                name = f"{fid}-{N:02d}-{pl}"
                a = lum_box(img, px, py, S, Wd, Hd)
                Image.fromarray(a).save(OUT / f"{name}.png")
                dots = (lm - np.array([px, py])) / S
                cx, cy = (c - np.array([px, py])) / S
                box = [cx - cw / 2, cy - ch / 2, cx + cw / 2, cy + ch / 2]
                meta["images"][name] = {"face": fid, "size": N, "placement": pl, "shape": [Hd, Wd],
                                        "scale_src_px_per_dot": S, "det_box": [round(v, 3) for v in box],
                                        "iod": float(np.hypot(*(dots[FA.IOD_PAIR[0]] - dots[FA.IOD_PAIR[1]]))),
                                        "landmarks": np.round(dots, 3).tolist()}
        print(f"{fid}: face {fw:.0f}px in {img.size}", file=sys.stderr)
    (OUT / "meta.json").write_text(json.dumps(meta))
    (OUT / "manifest.json").write_text(json.dumps({"detector": meta["detector"], "faces": meta["faces"], "skipped": meta["skipped"]}, indent=1))
    print("faces:", len(meta["faces"]), "kept,", len(meta["skipped"]), "skipped;", len(meta["images"]), "images in", OUT)


if __name__ == "__main__":
    main()
