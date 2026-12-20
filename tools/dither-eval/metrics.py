"""Metrics for judging 1-bit dithers against the luminance they came from.

Conventions: everything is in DARKNESS units, 0 = paper white, 1 = solid black.
The target is t = 1 - lum/255 (the convention every production method and DBS's
own error uses: sRGB code value treated as reflectance). A halftone is b in
{0, 1}, 1 = black dot. See README.md for the derivations and citations.
"""

from __future__ import annotations

import math
from functools import lru_cache

import numpy as np
from scipy import ndimage as ndi

# ---------------------------------------------------------------- geometry
DPI = 203.0
PITCH_MM = 25.4 / DPI  # 0.1251 mm
VIEW_MM = 300.0  # 30 cm viewing distance
DEG_PER_DOT = math.degrees(2 * math.atan(PITCH_MM / 2 / VIEW_MM))
DOTS_PER_DEG = 1.0 / DEG_PER_DOT  # ~41.9; Nyquist ~20.9 cycles/degree


# ---------------------------------------------------------------- eye models
def nasanen(f_cpd: np.ndarray, L: float = 11.0) -> np.ndarray:
    """Näsänen (1984) CSF, H(f) = a L^b exp(-f / (c ln L + d)), parameters
    a=131.6, b=0.3188, c=0.525, d=3.91 as used by Kim & Allebach (2002), with
    adaptation luminance L = 11 cd/m^2. Normalised to H(0) = 1."""
    c, d = 0.525, 3.91
    return np.exp(-f_cpd / (c * math.log(L) + d))


def mannos_sakrison(f_cpd: np.ndarray) -> np.ndarray:
    """Mannos & Sakrison (1974), A(f) = 2.6 (0.0192 + 0.114 f) exp(-(0.114 f)^1.1),
    made low-pass by holding it at its peak value below the peak frequency
    (~8 cpd), the usual change when a CSF weights halftone error so the mean
    tone is not ignored. Normalised to 1 at DC."""
    A = lambda f: 2.6 * (0.0192 + 0.114 * f) * np.exp(-((0.114 * f) ** 1.1))
    fs = np.linspace(0.01, 30, 30000)
    fpk = fs[np.argmax(A(fs))]
    out = np.where(f_cpd < fpk, A(fpk), A(f_cpd))
    return out / A(fpk)


CSF_MODELS = {"nasanen": nasanen, "mannos": mannos_sakrison}
GAUSS_MODELS = {"g1.0": 1.0, "g1.5": 1.5, "g2.0": 2.0}
EYE_MODELS = list(CSF_MODELS) + list(GAUSS_MODELS)
PAD = 32


@lru_cache(maxsize=64)
def _csf_grid(name: str, hp: int, wp: int) -> np.ndarray:
    fy = np.fft.fftfreq(hp)[:, None]
    fx = np.fft.rfftfreq(wp)[None, :]
    f = np.hypot(fy, fx) * DOTS_PER_DEG  # cycles/dot -> cycles/degree
    return CSF_MODELS[name](f)


def eye(img: np.ndarray, model: str) -> np.ndarray:
    """Filter a darkness image by an eye model (mirror boundary)."""
    if model in GAUSS_MODELS:
        return ndi.gaussian_filter(img, GAUSS_MODELS[model], mode="mirror", truncate=4.0)
    if model.startswith("g") and model[1:].replace(".", "").isdigit():
        return ndi.gaussian_filter(img, float(model[1:]), mode="mirror", truncate=4.0)
    p = np.pad(img, PAD, mode="symmetric")
    H = _csf_grid(model, *p.shape)
    out = np.fft.irfft2(np.fft.rfft2(p) * H, s=p.shape)
    return out[PAD:-PAD, PAD:-PAD]


# ---------------------------------------------------------------- printer
# Circular dot overlap model (Pappas & Neuhoff 1995): each black dot prints as
# a solid disc of radius r (in dot pitches) centred on its cell; a cell's
# printed darkness is the fraction of its area covered by any disc. Pappas'
# alpha = r*sqrt(2); alpha = 1 is the smallest disc that fills a solid black
# area. Paper outside the image is white.
GAIN_MODELS = {"ideal": None, "gain-mild": 0.62, "gain-strong": 0.71}


@lru_cache(maxsize=8)
def _overlap_lut(r: float, n: int = 96) -> np.ndarray:
    s = (np.arange(n) + 0.5) / n - 0.5
    yy, xx = np.meshgrid(s, s, indexing="ij")
    masks = []
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            masks.append((yy - dy) ** 2 + (xx - dx) ** 2 <= r * r)
    lut = np.zeros(512)
    for code in range(512):
        m = np.zeros_like(yy, dtype=bool)
        for k in range(9):
            if code >> k & 1:
                m |= masks[k]
        lut[code] = m.mean()
    return lut


def print_model(b: np.ndarray, gain: str) -> np.ndarray:
    r = GAIN_MODELS[gain]
    if r is None:
        return b.astype(np.float64)
    lut = _overlap_lut(r)
    p = np.pad(b.astype(np.int32), 1)
    h, w = b.shape
    code = np.zeros((h, w), np.int32)
    k = 0
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            code |= p[1 + dy : 1 + dy + h, 1 + dx : 1 + dx + w] << k
            k += 1
    return lut[code]


def gain_facts() -> dict:
    out = {}
    for g, r in GAIN_MODELS.items():
        if r is None:
            continue
        lut = _overlap_lut(r)
        out[g] = {
            "radius_pitch": r,
            "radius_mm": r * PITCH_MM,
            "alpha": r * math.sqrt(2),
            "isolated_dot_area": math.pi * r * r,
            "solid_black_coverage": float(lut[511]),
            "lone_white_hole_coverage": float(lut[511 & ~(1 << 4)]),
        }
    return out


# ---------------------------------------------------------------- SSIM
def _ssim_maps(x, y, sigma=1.5):
    C1, C2 = (0.01) ** 2, (0.03) ** 2
    f = lambda a: ndi.gaussian_filter(a, sigma, mode="mirror", truncate=3.5)
    mx, my = f(x), f(y)
    sxx = f(x * x) - mx * mx
    syy = f(y * y) - my * my
    sxy = f(x * y) - mx * my
    lum = (2 * mx * my + C1) / (mx * mx + my * my + C1)
    cs = (2 * sxy + C2) / (sxx + syy + C2)
    return lum, cs


def ssim(x, y) -> float:
    l, cs = _ssim_maps(x, y)
    return float((l * cs).mean())


MS_W = (0.0448, 0.2856, 0.3001, 0.2363, 0.1333)


def ms_ssim(x, y) -> float:
    """Wang, Simoncelli & Bovik (2003), 5 scales, 2x2 mean downsampling;
    negative contrast-structure terms clipped to 0 before the power."""
    val = 1.0
    for i, wt in enumerate(MS_W):
        l, cs = _ssim_maps(x, y)
        if i == len(MS_W) - 1:
            val *= max(float((l * cs).mean()), 0.0) ** wt
        else:
            val *= max(float(cs.mean()), 0.0) ** wt
            h, w = (x.shape[0] // 2) * 2, (x.shape[1] // 2) * 2
            x = x[:h, :w].reshape(h // 2, 2, w // 2, 2).mean((1, 3))
            y = y[:h, :w].reshape(h // 2, 2, w // 2, 2).mean((1, 3))
    return val


# ---------------------------------------------------------------- edges
def edge_metrics(t: np.ndarray, b: np.ndarray, model: str = "nasanen") -> dict:
    from skimage.feature import canny

    et, eb = eye(t, model), eye(b.astype(np.float64), model)
    gty, gtx = ndi.sobel(et, 0, mode="mirror"), ndi.sobel(et, 1, mode="mirror")
    gby, gbx = ndi.sobel(eb, 0, mode="mirror"), ndi.sobel(eb, 1, mode="mirror")
    mt, mb = np.hypot(gtx, gty), np.hypot(gbx, gby)
    mag_corr = float(np.corrcoef(mt.ravel(), mb.ravel())[0, 1])
    strong = mt >= np.quantile(mt, 0.75)
    cosang = (gtx * gbx + gty * gby) / np.maximum(mt * mb, 1e-12)
    grad_cos = float((mt * cosang)[strong].sum() / mt[strong].sum())
    # Canny at a blurred scale (sigma 2 dots) with ONE pair of absolute
    # thresholds taken from the original (80th/90th percentile of its smoothed
    # gradient), applied to both, so a noisy halftone cannot normalise away
    # its noise. F-score with 2-dot tolerance (Martin et al. 2004 style).
    sm = ndi.gaussian_filter(t, 2.0, mode="nearest")
    mag = np.hypot(ndi.sobel(sm, 0), ndi.sobel(sm, 1))
    lo, hi = np.quantile(mag, 0.80), np.quantile(mag, 0.90)
    if hi <= 1e-9:
        f1 = float("nan")
    else:
        Et = canny(t, sigma=2.0, low_threshold=lo, high_threshold=hi)
        Eb = canny(b.astype(np.float64), sigma=2.0, low_threshold=lo, high_threshold=hi)
        if Et.sum() == 0 or Eb.sum() == 0:
            f1 = 0.0
        else:
            dt = ndi.distance_transform_edt(~Et)
            db = ndi.distance_transform_edt(~Eb)
            prec = float((dt[Eb] <= 2.0).mean())
            rec = float((db[Et] <= 2.0).mean())
            f1 = 0.0 if prec + rec == 0 else 2 * prec * rec / (prec + rec)
    return {"grad_mag_corr": mag_corr, "grad_cos": grad_cos, "edge_f1": f1}


# ---------------------------------------------------------------- photo metrics
def photo_metrics(lum: np.ndarray, b: np.ndarray) -> dict:
    t = 1.0 - lum.astype(np.float64) / 255.0
    out = {}
    eyes_t = {m: eye(t, m) for m in EYE_MODELS}
    for g in GAIN_MODELS:
        p = print_model(b, g)
        for m in EYE_MODELS:
            ep = eye(p, m)
            out[f"rmse/{m}/{g}"] = float(np.sqrt(np.mean((ep - eyes_t[m]) ** 2)))
    eb = eye(b.astype(np.float64), "nasanen")
    out["ssim"] = ssim(eyes_t["nasanen"], eb)
    out["ms_ssim"] = ms_ssim(eyes_t["nasanen"], eb)
    out.update(edge_metrics(t, b))
    return out


# Direction of each metric: +1 higher is better, -1 lower is better.
def direction(metric: str) -> int:
    if "rmse/" in metric or "/nme/" in metric:  # incl. face-region metrics, e.g. feat/rmse/..., legib/nme/...
        return -1
    if metric.startswith(("dead/", "tone_mae", "onset")):  # extremes.py: dead swaths (lower is better)
        return -1
    if metric.startswith(("rmse", "ramp_mae", "wedge_tone", "lowfreq", "aniso", "flat_", "violations")):
        return -1
    return +1


# ---------------------------------------------------------------- synthetic
def ramp_metrics(lum, b, box: int = 16) -> dict:
    t = 1.0 - lum.astype(np.float64) / 255.0
    out = {}
    k = np.ones(box) / box
    tc = np.convolve(t.mean(0), k, mode="valid")
    for g in GAIN_MODELS:
        pc = np.convolve(print_model(b, g).mean(0), k, mode="valid")
        out[f"ramp_mae/{g}"] = float(np.abs(pc - tc).mean())
    return out


def wedge_metrics(lum, b, layout, patch) -> dict:
    hl_any, sh_any, sh_any_strong, tone_err, viol = [], [], [], {g: [] for g in GAIN_MODELS}, 0
    prints = {g: print_model(b, g) for g in GAIN_MODELS}
    for lv, y0, x0 in layout:
        sl = (slice(y0, y0 + patch), slice(x0, x0 + patch))
        bb = b[sl]
        if lv == 255:
            viol += int(bb.sum())
            continue
        if lv == 0:
            viol += int((1 - bb).sum())
            continue
        target = 1 - lv / 255
        for g in GAIN_MODELS:
            tone_err[g].append(abs(prints[g][sl].mean() - target))
        if lv >= 230:
            hl_any.append(bb.sum() > 0)
        elif lv <= 25:
            sh_any.append((1 - bb).sum() > 0)
            sh_any_strong.append(bool((prints["gain-strong"][sl] <= 0.9).any()))
    out = {
        "highlight_retention": float(np.mean(hl_any)),
        "shadow_retention": float(np.mean(sh_any)),
        "shadow_retention/gain-strong": float(np.mean(sh_any_strong)),
        "violations_pure": viol,
    }
    for g in GAIN_MODELS:
        out[f"wedge_tone_mae/{g}"] = float(np.mean(tone_err[g]))
    return out


def flat_metrics(lum, b, seg: int = 64) -> dict:
    """Texture of a flat grey: Bartlett-averaged periodogram (Ulichney 1987;
    Lau & Arce 2008) over 64x64 segments of rows 64..255, central 256 columns
    (skips the error-diffusion start-up at the top)."""
    g = 1 - float(lum.mean()) / 255
    h, w = b.shape
    x0 = (w - 256) // 2
    region = b[64:256, x0 : x0 + 256].astype(np.float64)
    P = np.zeros((seg, seg))
    n = 0
    for y in range(0, region.shape[0] - seg + 1, seg):
        for x in range(0, region.shape[1] - seg + 1, seg):
            s = region[y : y + seg, x : x + seg]
            P += np.abs(np.fft.fft2(s - s.mean())) ** 2 / s.size
            n += 1
    P /= n
    f = np.hypot(np.fft.fftfreq(seg)[:, None], np.fft.fftfreq(seg)[None, :])
    ring = np.rint(f * seg).astype(int)
    fg = math.sqrt(g) if g <= 0.5 else math.sqrt(1 - g)  # principal frequency
    ac = P[ring > 0].sum()
    low = P[(ring > 0) & (f < fg / 2)].sum()
    # Anisotropy only over annuli holding real power (mean > 1% of the
    # pattern's variance g(1-g), the mean of P); a blank or single-frequency
    # pattern has none and gives nan (reported, excluded from averages).
    an = []
    floor = 0.01 * max(region.var(), 1e-12)
    for k in range(1, seg // 2):
        v = P[ring == k]
        # Also need >= 10 minority dots per segment: a field of a few lone
        # dots has a flat (white) spectrum and would read as perfectly
        # isotropic, rewarding a method that drops the tone.
        m = region.mean()
        if min(m, 1 - m) * seg * seg >= 10 and v.mean() > floor:
            an.append(v.var() / v.mean() ** 2)
    t = np.full(b.shape, g)
    out = {
        "lowfreq_frac": float(low / ac) if ac > 0 else 0.0,
        "aniso_db": float(10 * np.log10(np.mean(an))) if an else float("nan"),
        "flat_tone_err/ideal": float(abs(region.mean() - g)),
        "flat_tone_err/gain-mild": float(abs(print_model(b, "gain-mild")[64:256, x0 : x0 + 256].mean() - g)),
        "flat_noise/nasanen": float(np.sqrt(np.mean((eye(b.astype(float), "nasanen") - t)[64:256, x0 : x0 + 256] ** 2))),
        "flat_noise/g1.5": float(np.sqrt(np.mean((eye(b.astype(float), "g1.5") - t)[64:256, x0 : x0 + 256] ** 2))),
    }
    return out
