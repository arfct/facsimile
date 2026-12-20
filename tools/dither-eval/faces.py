"""Low-resolution face tests: landmark regions, region metrics, legibility.

Landmarks come from MediaPipe Face Landmarker (478-point face mesh incl.
irises; Apache-2.0 code and model `face_landmarker.task`, float16 v1). They
are located once on the ORIGINAL full-resolution photo (fetch_faces.py) and
mapped exactly into dot coordinates through the same box used to render the
dot image, so they are ground truth for every method.

Coordinates: continuous, dot (i, j) covers [i, i+1) x [j, j+1).
"""

from __future__ import annotations

import math
from functools import lru_cache
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage as ndi

import metrics as M

HERE = Path(__file__).resolve().parent
MODEL = HERE / "corpus" / "models" / "face_landmarker.task"
MODEL_URL = "https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task"
SIZES = (24, 40, 64)  # face width in dots (cheek to cheek, landmarks 234-454)
PLACEMENTS = ("crop", "frame")
CROP_W, CROP_H = 1.75, 2.25  # close crop, in face widths
FRAME = (384, 288)
DET_PX = 256  # legibility: the detector window is upscaled to this width
LEGIB_EYE = "nasanen"
LEGIB_GAINS = ("ideal", "gain-mild")
PCK_T = 0.10  # a landmark is "found" within 0.10 inter-ocular distances
REGION_NAMES = ("eyes", "brows", "nose", "mouth", "outline")
IOD_PAIR = (33, 263)  # outer eye corners (300-W style inter-ocular distance)


def connections() -> dict[str, list[tuple[int, int]]]:
    from mediapipe.tasks.python.vision import FaceLandmarksConnections as C

    e = lambda xs: [(c.start, c.end) for c in xs]
    return {
        "eyes": e(C.FACE_LANDMARKS_LEFT_EYE) + e(C.FACE_LANDMARKS_RIGHT_EYE) + e(C.FACE_LANDMARKS_LEFT_IRIS) + e(C.FACE_LANDMARKS_RIGHT_IRIS),
        "brows": e(C.FACE_LANDMARKS_LEFT_EYEBROW) + e(C.FACE_LANDMARKS_RIGHT_EYEBROW),
        "nose": e(C.FACE_LANDMARKS_NOSE),
        "mouth": e(C.FACE_LANDMARKS_LIPS),
        "outline": e(C.FACE_LANDMARKS_FACE_OVAL),
        # for hulls: left and right parts are separate convex pieces
        "_eye_l": e(C.FACE_LANDMARKS_LEFT_EYE) + e(C.FACE_LANDMARKS_LEFT_IRIS),
        "_eye_r": e(C.FACE_LANDMARKS_RIGHT_EYE) + e(C.FACE_LANDMARKS_RIGHT_IRIS),
        "_brow_l": e(C.FACE_LANDMARKS_LEFT_EYEBROW),
        "_brow_r": e(C.FACE_LANDMARKS_RIGHT_EYEBROW),
    }


# ------------------------------------------------------------------ detector
_LM = None


def landmarker(num_faces: int = 1):
    global _LM
    if _LM is None or _LM[0] != num_faces:
        from mediapipe.tasks.python import BaseOptions, vision

        opts = vision.FaceLandmarkerOptions(
            base_options=BaseOptions(model_asset_path=str(MODEL)),
            running_mode=vision.RunningMode.IMAGE,
            num_faces=num_faces,
            min_face_detection_confidence=0.5,
            min_face_presence_confidence=0.5,
        )
        _LM = (num_faces, vision.FaceLandmarker.create_from_options(opts))
    return _LM[1]


def detect(rgb: np.ndarray, num_faces: int = 1) -> np.ndarray | None:
    """Landmarks (478, 2) in pixel coordinates of rgb, largest face, or None."""
    import mediapipe as mp

    img = mp.Image(image_format=mp.ImageFormat.SRGB, data=np.ascontiguousarray(rgb, dtype=np.uint8))
    r = landmarker(num_faces).detect(img)
    if not r.face_landmarks:
        return None
    h, w = rgb.shape[:2]
    best = None
    for f in r.face_landmarks:
        p = np.array([[q.x * w, q.y * h] for q in f])
        if best is None or np.ptp(p[:, 0]) > np.ptp(best[:, 0]):
            best = p
    return best


# ------------------------------------------------------------------ regions
def _raster(draw_fn, shape, ss) -> np.ndarray:
    h, w = shape
    im = Image.new("1", (w * ss, h * ss), 0)
    draw_fn(ImageDraw.Draw(im))
    return np.asarray(im, dtype=bool)


def region_weights(lm: np.ndarray, shape, margin: float, conn=None, ss: int = 6) -> dict[str, np.ndarray]:
    """Fractional per-dot weights of each feature region: the convex hull of
    the region's landmarks (eyes, brows, nose, mouth; left/right separately),
    or a band along the face oval (outline), grown by `margin` dots."""
    from scipy.spatial import ConvexHull

    conn = conn or connections()
    out = {}
    pieces = {"eyes": ["_eye_l", "_eye_r"], "brows": ["_brow_l", "_brow_r"], "nose": ["nose"], "mouth": ["mouth"]}
    for name, parts in pieces.items():
        def draw(d, parts=parts):
            for part in parts:
                idx = sorted({i for c in conn[part] for i in c})
                pts = lm[idx] * ss
                hull = pts[ConvexHull(pts).vertices]
                d.polygon([tuple(p) for p in hull], fill=1, outline=1)
        out[name] = _raster(draw, shape, ss)

    def draw_oval(d):
        for a, b in conn["outline"]:
            d.line([tuple(lm[a] * ss), tuple(lm[b] * ss)], fill=1, width=1)
    out["outline"] = _raster(draw_oval, shape, ss)
    h, w = shape
    res = {}
    for name, m in out.items():
        grown = ndi.distance_transform_edt(~m) <= margin * ss
        res[name] = grown.reshape(h, ss, w, ss).mean((1, 3))
    res["features"] = np.maximum.reduce([res[n] for n in REGION_NAMES])
    return res


def margin_for(face_w: float) -> float:
    return max(1.0, face_w / 24.0)


# ------------------------------------------------------------------ metrics
def _wmean(x, w):
    return float((x * w).sum() / max(w.sum(), 1e-12))


def region_metrics(lum: np.ndarray, b: np.ndarray, regions: dict) -> dict:
    """Eye-filtered RMSE (all eye models x printers) and SSIM inside the
    feature regions. Filtering is done on the whole image; only the error is
    pooled over the region."""
    t = 1.0 - lum.astype(np.float64) / 255.0
    out = {}
    eyes_t = {m: M.eye(t, m) for m in M.EYE_MODELS}
    for g in M.GAIN_MODELS:
        p = M.print_model(b, g)
        for m in M.EYE_MODELS:
            e2 = (M.eye(p, m) - eyes_t[m]) ** 2
            out[f"feat/rmse/{m}/{g}"] = math.sqrt(_wmean(e2, regions["features"]))
            if m == "nasanen" and g in ("ideal", "gain-mild"):
                for r in REGION_NAMES:
                    out[f"{r}/rmse/{m}/{g}"] = math.sqrt(_wmean(e2, regions[r]))
    l, cs = M._ssim_maps(eyes_t["nasanen"], M.eye(b.astype(np.float64), "nasanen"))
    smap = l * cs
    out["feat/ssim"] = _wmean(smap, regions["features"])
    for r in REGION_NAMES:
        out[f"{r}/ssim"] = _wmean(smap, regions[r])
    return out


def det_window(dark: np.ndarray, box) -> tuple[np.ndarray, float, float, float]:
    """Cut box (x0, y0, x1, y1, dots; may run off the image: edge-replicated)
    from a darkness map, upscale (bicubic) to DET_PX wide, return RGB uint8 and
    the mapping (x0, y0, k)."""
    x0, y0, x1, y1 = box
    ix0, iy0, ix1, iy1 = math.floor(x0), math.floor(y0), math.ceil(x1), math.ceil(y1)
    h, w = dark.shape
    pad = max(0, -ix0, -iy0, ix1 - w, iy1 - h)
    d = np.pad(dark, pad, mode="edge") if pad else dark
    sub = d[iy0 + pad : iy1 + pad, ix0 + pad : ix1 + pad]
    lum = np.clip(np.rint(255 * (1 - sub)), 0, 255).astype(np.uint8)
    k = DET_PX / sub.shape[1]
    big = Image.fromarray(lum).resize((DET_PX, max(1, round(sub.shape[0] * k))), Image.BICUBIC)
    rgb = np.repeat(np.asarray(big)[..., None], 3, axis=2)
    return rgb, ix0, iy0, k


@lru_cache(maxsize=1)
def legib_index() -> np.ndarray:
    c = connections()
    return np.array(sorted({i for n in REGION_NAMES for e in c[n] for i in e}))


def legibility(dark: np.ndarray, box, gt: np.ndarray) -> dict:
    """Run the landmark detector on an eye-filtered darkness map; compare with
    the ground-truth landmarks (dots). NME = mean error over the feature-region
    landmarks / inter-ocular distance; PCK = fraction within PCK_T IODs (0 when
    no face is found)."""
    rgb, x0, y0, k = det_window(dark, box)
    p = detect(rgb)
    idx = legib_index()
    if p is None:
        return {"det": 0.0, "nme": float("nan"), "pck": 0.0}
    p = p / k + np.array([x0, y0])
    iod = float(np.hypot(*(gt[IOD_PAIR[0]] - gt[IOD_PAIR[1]])))
    err = np.hypot(*(p[idx] - gt[idx]).T) / iod
    return {"det": 1.0, "nme": float(err.mean()), "pck": float((err < PCK_T).mean())}


def legibility_metrics(b: np.ndarray, box, gt: np.ndarray) -> dict:
    out = {}
    for g in LEGIB_GAINS:
        e = np.clip(M.eye(M.print_model(b, g), LEGIB_EYE), 0, 1)
        r = legibility(e, box, gt)
        for k, v in r.items():
            out[f"legib/{k}/{g}"] = v
    return out


def ceiling(lum: np.ndarray, box, gt: np.ndarray) -> dict:
    """Detector on the ORIGINAL dot-resolution luminance, unfiltered and
    eye-filtered (the ceiling a halftone can reach)."""
    t = 1.0 - lum.astype(np.float64) / 255.0
    out = {}
    for tag, img in (("raw", t), (LEGIB_EYE, np.clip(M.eye(t, LEGIB_EYE), 0, 1))):
        for k, v in legibility(img, box, gt).items():
            out[f"{k}/{tag}"] = v
    return out
