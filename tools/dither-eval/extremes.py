"""Extreme-tone metrics: dead swaths and highlight/shadow detail.

Requirement (Nicholas): avoid huge swaths of pure white and black where the
image has detail, and keep variation near the extremes instead of clipping it
(cf. dither noise added before quantisation in CD mastering).

These metrics are SECONDARY: they are reported with the harness's paired
statistics in their own section and do not change the pre-registered primary
verdict rule. All definitions below are fixed before any new method output was
looked at.

Dead swaths (photos, faces not included; mild dot-gain printer):
  p = print_model(b, "gain-mild")              per-cell ink coverage
  white cell: p == 0 (no dot in the 3x3 neighbourhood)
  black cell: p >= coverage of a fully inked neighbourhood (0.969 at mild gain)
  A WIN x WIN window (WIN = 8 dots = 1.0 mm, 0.19 deg at 30 cm) is a solid
  white (black) window when every cell is white (black). It is DEAD when the
  original (darkness t = 1 - lum/255, same window) has
    detail: std(t) >= DETAIL_FLOOR (4/255, above 8-bit steps and film grain), or
    tone:   sum(t) >= TONE_DOTS (2) for white windows, sum(1 - t) >= 2 for
            black ones, i.e. the target asks for at least 2 dots (holes) there.
  The dead mask is the union of dead windows.
  dead/area           share of the image covered by dead windows (any cause)
  dead/detail/area    the same, detail criterion only
  dead/white/area, dead/black/area
  dead/largest        largest 8-connected dead region, in dots (x 0.0157 mm^2)
  Lower is better for all.

Real highlights and shadows (photos):
  hl mask: t < 0.10; sh mask: t > 0.90 (original at dot resolution).
  hl/corr/<gain>  Pearson correlation, over the mask, of eye-filtered printed
                  darkness and eye-filtered target (Nasanen eye). Tests whether
                  the print follows the variation inside highlights (offsets do
                  not count). Higher is better.
  hl/rmse/nasanen/<gain>  eye-filtered RMSE pooled over the mask.
  Defined only when the mask covers >= MIN_MASK of the image and the filtered
  target varies inside it (std >= 0.004); otherwise the photo is left out of
  that metric's test (n reported).

Synthetic extreme tests (corpus/extremes, held out, made by make_extremes.py):
  ext-<hl|sh>-<sine|noise>-b<base>-a<amp>: base darkness 2/4/6 % (hl) or
  94/96/98 % (sh), amplitude 1/2/3 %: a vertical-bar sine (period 32 dots =
  1.3 cycles/deg) or smoothed noise (Gaussian sigma 3 dots, peak-to-peak ~ 2 x amp).
  ext/corr/<gain>: as hl/corr over the image minus a 16-dot margin. n = 18 per
  side, paired over tests.
  ext-ramp-hl / ext-ramp-sh: horizontal ramps 0..10 % and 90..100 % darkness.
  levels/<gain>: the ramp is cut into bins of one 8-bit code each (26 bins);
  printed mean darkness per bin (rows 8..end); a bin is a new level when its
  mean exceeds the running maximum by > LEVEL_EPS (0.25 code). Monotonic
  distinct levels, max 26. Higher is better. Also onset (hl: target darkness
  of the first bin with ink; sh: target darkness of the first bin that reaches
  the solid-black coverage) and tone MAE.
"""

from __future__ import annotations

import math

import numpy as np
from scipy import ndimage as ndi

import metrics as M

WIN = 8
DETAIL_FLOOR = 4 / 255
TONE_DOTS = 2.0
MIN_MASK = 0.01
HL, SH = 0.10, 0.90
MARGIN = 16
LEVEL_EPS = 0.25 / 255
GAINS = ("ideal", "gain-mild")
DOT_MM2 = M.PITCH_MM**2


def _box(a: np.ndarray, k: int) -> np.ndarray:
    """Sums of every k x k window (top-left anchored), shape (H-k+1, W-k+1)."""
    c = np.pad(np.cumsum(np.cumsum(a, 0), 1), ((1, 0), (1, 0)))
    return c[k:, k:] - c[:-k, k:] - c[k:, :-k] + c[:-k, :-k]


def _cover(anchor: np.ndarray, k: int) -> np.ndarray:
    """Union of the k x k windows whose anchors are set."""
    return _box(np.pad(anchor.astype(np.int32), k - 1), k) > 0


def dead_swaths(lum: np.ndarray, b: np.ndarray, gain: str = "gain-mild") -> tuple[dict, np.ndarray]:
    t = 1.0 - lum.astype(np.float64) / 255.0
    p = M.print_model(b, gain)
    full = float(M._overlap_lut(M.GAIN_MODELS[gain])[511]) if M.GAIN_MODELS[gain] else 1.0
    white = p <= 1e-9
    black = p >= full - 1e-9
    n = WIN * WIN
    s1, s2 = _box(t, WIN), _box(t * t, WIN)
    std = np.sqrt(np.maximum(s2 / n - (s1 / n) ** 2, 0))
    detail = std >= DETAIL_FLOOR
    wwin = _box(white.astype(np.int32), WIN) == n
    bwin = _box(black.astype(np.int32), WIN) == n
    w_tone = s1 >= TONE_DOTS
    b_tone = (n - s1) >= TONE_DOTS
    dw = _cover(wwin & (detail | w_tone), WIN)
    db = _cover(bwin & (detail | b_tone), WIN)
    dd = _cover((wwin | bwin) & detail, WIN)
    dead = dw | db
    lab, k = ndi.label(dead, structure=np.ones((3, 3)))
    largest = int(np.bincount(lab.ravel())[1:].max()) if k else 0
    out = {"dead/area": float(dead.mean()), "dead/detail/area": float(dd.mean()), "dead/white/area": float(dw.mean()),
           "dead/black/area": float(db.mean()), "dead/largest": float(largest)}
    return out, dead


def _corr(target: np.ndarray, printed: np.ndarray) -> float:
    if target.size < 16 or np.std(target) < 1e-9:
        return float("nan")
    if np.std(printed) < 1e-12:  # flat print under a varying target: tracks nothing
        return 0.0
    return float(np.corrcoef(target, printed)[0, 1])


def extreme_photo_metrics(lum: np.ndarray, b: np.ndarray) -> dict:
    t = 1.0 - lum.astype(np.float64) / 255.0
    et = M.eye(t, "nasanen")
    out, _ = dead_swaths(lum, b)
    masks = {"hl": t < HL, "sh": t > SH}
    for g in GAINS:
        ep = M.eye(M.print_model(b, g), "nasanen")
        for k, m in masks.items():
            ok = m.mean() >= MIN_MASK and et[m].std() >= 0.004
            out[f"{k}/corr/{g}"] = _corr(et[m], ep[m]) if ok else float("nan")
            out[f"{k}/rmse/nasanen/{g}"] = float(np.sqrt(np.mean((ep[m] - et[m]) ** 2))) if ok else float("nan")
    for k, m in masks.items():
        out[f"{k}/share"] = float(m.mean())
    return out


def texture_metrics(lum: np.ndarray, b: np.ndarray) -> dict:
    t = 1.0 - lum.astype(np.float64) / 255.0
    sl = (slice(MARGIN, -MARGIN), slice(MARGIN, -MARGIN))
    et = M.eye(t, "nasanen")[sl].ravel()
    out = {}
    for g in GAINS:
        ep = M.eye(M.print_model(b, g), "nasanen")[sl].ravel()
        out[f"ext/corr/{g}"] = _corr(et, ep)
        out[f"ext/rmse/nasanen/{g}"] = float(np.sqrt(np.mean((ep - et) ** 2)))
    out["ext/ink"] = float(b.mean())
    return out


def ramp_levels(lum: np.ndarray, b: np.ndarray, side: str) -> dict:
    codes = lum[0]
    order = np.unique(codes)[::-1]  # darkness increasing: lum decreasing
    out = {}
    for g in GAINS + ("gain-strong",):
        p = M.print_model(b, g)[8:]
        full = float(M._overlap_lut(M.GAIN_MODELS[g])[511]) if M.GAIN_MODELS[g] else 1.0
        means = np.array([p[:, codes == c].mean() for c in order])
        target = 1 - order / 255.0
        levels, run = 1, means[0]
        for v in means[1:]:
            if v > run + LEVEL_EPS:
                levels += 1
                run = v
        out[f"levels/{g}"] = levels
        out[f"tone_mae/{g}"] = float(np.abs(means - target).mean())
        if side == "hl":
            ink = np.nonzero(means > 0)[0]
            out[f"onset/{g}"] = float(target[ink[0]]) if len(ink) else float("nan")
        else:
            sat = np.nonzero(means >= full - 1e-9)[0]
            out[f"onset/{g}"] = float(target[sat[0]]) if len(sat) else float("nan")
    out["bins"] = int(len(order))
    return out


# ------------------------------------------------------------------ statistics
def paired(per_image: dict, pairs, groups: dict, compare, holm) -> list[dict]:
    """groups: name -> (metric list, per_image dict). Each group is compared on
    the images where all its metrics are finite; Holm is then re-applied over
    every metric of the section (one family per comparison)."""
    res = []
    for a, b in pairs:
        rows, ns = {}, {}
        for gname, (mets, pim) in groups.items():
            names = [n for n in pim[a] if n in pim[b] and all(math.isfinite(pim[a][n][m]) and math.isfinite(pim[b][n][m]) for m in mets)]
            if len(names) < 3:  # too few images under this split: report as untestable
                for m in mets:
                    rows[f"{gname}:{m}"] = {"n": len(names), "mean_a": float("nan"), "mean_b": float("nan"), "median_diff": float("nan"),
                                            "ci95": [float("nan"), float("nan")], "wins": 0, "losses": 0, "p": 1.0}
                ns[gname] = len(names)
                continue
            sub = {a: {n: pim[a][n] for n in names}, b: {n: pim[b][n] for n in names}}
            c = compare(sub, a, b, mets, primary=mets)
            for m in mets:
                rows[f"{gname}:{m}"] = c["metrics"][m]
            ns[gname] = len(names)
        keys = list(rows)
        adj = holm([rows[k]["p"] for k in keys])
        for k, p in zip(keys, adj):
            r = rows[k]
            r["p_holm"] = p
            s = M.direction(k.split(":", 1)[1])
            lo, hi = r["ci95"]
            sig = p < 0.05 and (lo > 0 or hi < 0)
            r["verdict"] = "better" if sig and s * r["median_diff"] > 0 else "worse" if sig and s * r["median_diff"] < 0 else "n.s."
        key = [k for k in keys if k.endswith(("dead/area", "corr/gain-mild"))]
        worse = [k for k in keys if rows[k]["verdict"] == "worse"]
        if all(rows[k]["verdict"] == "better" for k in key) and not worse:
            v = "BETTER at the extremes"
        elif worse:
            v = "WORSE on: " + ", ".join(worse)
        else:
            v = "NOT PROVEN"
        res.append({"a": a, "b": b, "metrics": rows, "n": ns, "key": key, "verdict": v,
                    "better_count": sum(r["verdict"] == "better" for r in rows.values()), "worse": worse})
    return res
