"""Ablation: the same measures for several settings of Lattice, on the six
development photos and the three face frames (frames and close crops).

  uv run --with torch --with numpy --with pillow --with scikit-image \
      --with opencv-python-headless python tools/gpu-dither/ablate.py \
      NAME key=value ... -- NAME key=value ... [--baselines] [--json FILE]

Measures (means):
  eye_i, eye_g   eye-filtered RMS error %, ideal dots and round dots r 0.60
  ssim_i         SSIM of the blurred print against the blurred photo, ideal
  f1_i, f1_g     Canny edges (sigma 2 dots) of the print against the photo's:
                 F1, an edge counting as matched within 1 dot
  fssim          the SSIM map averaged over the face boxes (ideal dots)
  fscore         YuNet's confidence in each face of the simulated print, mean
                 over the 9 faces in the frame and the 9 close crops
  ffound         of those 18, the faces scoring 0.6 or more
"""
from __future__ import annotations

import ast
import json
import sys
from pathlib import Path

import numpy as np
import torch
from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import dev  # noqa: E402
import dither as lattice  # noqa: E402
import faces  # noqa: E402

PHOTOS = ["astronaut-576", "bath-384", "bath-576", "camera-384", "cat-384", "coffee-576"]


def canny(a: np.ndarray) -> np.ndarray:
    from skimage.feature import canny as sk

    return sk(a, sigma=2.0, low_threshold=0.04, high_threshold=0.10)


def edge_f1(photo_edges: np.ndarray, print_dark: np.ndarray) -> float:
    from scipy.ndimage import binary_dilation

    e = canny(print_dark)
    k = np.ones((3, 3), bool)
    tp_p = (e & binary_dilation(photo_edges, k)).sum()
    tp_r = (photo_edges & binary_dilation(e, k)).sum()
    prec = tp_p / max(1, e.sum())
    rec = tp_r / max(1, photo_edges.sum())
    return float(2 * prec * rec / max(1e-9, prec + rec))


def photo_row(lum: np.ndarray, dots: np.ndarray) -> dict:
    t = torch.tensor(1 - lum / 255.0, dtype=torch.float64)
    pe = canny(t.numpy())
    out = {}
    for tag, radius in (("i", 0.0), ("g", 0.60)):
        p = dev.printed(dots, radius)
        out[f"eye_{tag}"] = 100 * float(dev.blur(p - t, 1.5).pow(2).mean().sqrt())
        out[f"f1_{tag}"] = edge_f1(pe, p.numpy())
        if tag == "i":
            out["ssim_i"] = float(dev.ssim_map(dev.blur(p, 1.2), dev.blur(t, 1.2)).mean())
    return out


def face_row(lum: np.ndarray, dots: np.ndarray, boxes: list, face_w: int) -> dict:
    t = torch.tensor(1 - lum / 255.0, dtype=torch.float64)
    p = dev.printed(dots, 0.0)
    sm = dev.ssim_map(dev.blur(p, 1.2), dev.blur(t, 1.2))
    mask = torch.zeros_like(t, dtype=torch.bool)
    for b in boxes:
        x, y, w, h = [int(round(v)) for v in b["box"]]
        mask[max(0, y) : y + h, max(0, x) : x + w] = True
    # The detector's confidence in each face of the simulated print (round
    # dots r 0.60, blurred at sigma 1 dot, enlarged): its best score, 0 to 1.
    import cv2

    soft = dev.blur(dev.printed(dots, 0.60), 1.0).numpy()
    grey = np.rint((1 - soft) * 255).clip(0, 255).astype(np.uint8)
    scores = []
    for b in boxes:
        x, y, w, h = b["box"]
        m = 0.6 * w
        x0, y0 = int(max(0, x - m)), int(max(0, y - m))
        x1, y1 = int(min(grey.shape[1], x + w + m)), int(min(grey.shape[0], y + h + m))
        k = 320.0 / (x1 - x0)
        crop = cv2.resize(grey[y0:y1, x0:x1], None, fx=k, fy=k, interpolation=cv2.INTER_CUBIC)
        det = cv2.FaceDetectorYN.create(str(faces.SRC / "yunet.onnx"), "", (crop.shape[1], crop.shape[0]), 0.02, 0.3, 50)
        _, f = det.detect(np.ascontiguousarray(np.repeat(crop[:, :, None], 3, axis=2)))
        scores.append(0.0 if f is None or len(f) == 0 else float(max(r[14] for r in f)))
    return {"fssim": float(sm[mask].mean()), "scores": scores}


def evaluate(run) -> dict:
    """run(lum float64 [H, W], boxes or None) -> dots. boxes: the face boxes,
    given only for the face images."""
    rows = []
    for name in PHOTOS:
        lum = np.asarray(Image.open(dev.DEV / f"{name}.png").convert("L"), dtype=np.float64)
        rows.append(photo_row(lum, run(lum, None)))
    out = {k: float(np.mean([r[k] for r in rows])) for k in rows[0]}
    truth = json.loads((dev.DEV / "faces.json").read_text())
    for face_w in faces.SIZES:
        boxes = truth[str(face_w)]
        lum = np.asarray(Image.open(dev.DEV / f"faces-{face_w}.png").convert("L"), dtype=np.float64)
        bx = lambda bs: [list(b["box"]) for b in bs]
        fr = face_row(lum, run(lum, bx(boxes)), boxes, face_w)
        cr = [face_row(cl, run(cl, bx([cb])), [cb], face_w) for cl, cb in faces.crops(lum, boxes, face_w)]
        out[f"fssim{face_w}"] = (fr["fssim"] + float(np.mean([c["fssim"] for c in cr]))) / 2
        sc = fr["scores"] + [c["scores"][0] for c in cr]
        out[f"fscore{face_w}"] = float(np.mean(sc))
        out[f"ffound{face_w}"] = float(np.sum(np.array(sc) >= 0.6))
    return out


def main() -> None:
    args = sys.argv[1:]
    out_json = None
    if "--json" in args:
        i = args.index("--json")
        out_json = Path(args[i + 1])
        del args[i : i + 2]
    base = "--baselines" in args
    args = [a for a in args if a != "--baselines"]
    groups, cur = [], []
    for a in args:
        if a == "--":
            groups.append(cur)
            cur = []
        else:
            cur.append(a)
    if cur:
        groups.append(cur)
    table = {}
    if base:
        for m in ("atkinson", "dbs"):
            table[m] = evaluate(lambda lum, boxes, m=m: dev.baseline(m, lum)[0])
    for g in groups:
        params = lattice.Params()
        use_boxes = "+boxes" in g
        for kv in [a for a in g[1:] if a != "+boxes"]:
            k, v = kv.split("=", 1)
            assert hasattr(params, k), k
            setattr(params, k, ast.literal_eval(v))
        engine = lattice.Lattice(params)
        table[g[0]] = evaluate(lambda lum, boxes: engine.run(lum.astype(np.float32), faces=boxes if use_boxes else None))
    keys = list(next(iter(table.values())))
    print(f"{'':22s}" + " ".join(f"{k:>9s}" for k in keys))
    for name, row in table.items():
        print(f"{name:22s}" + " ".join(f"{row[k]:9.3f}" for k in keys))
    if out_json:
        old = json.loads(out_json.read_text()) if out_json.exists() else {}
        old.update(table)
        out_json.write_text(json.dumps(old, indent=1))


if __name__ == "__main__":
    main()
