"""Lattice: a multi-pass, data-parallel 1-bit halftone for thermal print heads.

    uv run --with torch --with numpy --with pillow python tools/gpu-dither/dither.py IN.png OUT.png
    uv run --with torch --with numpy --with pillow python tools/gpu-dither/dither.py --batch IN_DIR OUT_DIR

IN.png is 8-bit greyscale at the printer's dot resolution, 255 = white.
OUT.png is 1-bit, the same size, 0 = black dot, 255 = white.

The method minimises one energy over the whole image:

    E(b) = sum over views g of v_g * sum over pixels x of
           ((k * (P_g(b) - t))(x))^2

  b    the dots, 1 = black
  P_g  the dots as a printer of dot gain g prints them. By default two
       printers score the same dots: one with square dots (weight 0.8) and one
       whose black dot covers 0.05 of each white edge-neighbour (weight 0.2)
  t    the photo's darkness, 0..1, after a narrow unsharp mask and a soft
       knee that keeps a few dots in near-white and a few holes in near-black
  k    the eye: Nasanen's contrast sensitivity at 203 dpi and 30 cm

The band-pass, contour and feature-lift terms of the first version are still
in the code and are off by default (weights 0): each lowered edge F1 or SSIM
on the judge's dev split. Face boxes are optional (--faces). Inside one a
feature lift scaled to the face is applied to the target.

in whole-image passes with no raster order:

  1. seed    one pass: the target density against a blue-noise threshold table
  2. anneal  200 passes: every pixel scores its toggle and its eight swaps
             from the gradient, plus T * ln(hash); the lowest negative score
             in each 5 x 5 neighbourhood is applied, all together. T falls
             linearly to zero.
  3. search  the same without the noise term, and each move is checked
             against the true energy around it and undone if it did not pay.
             Repeats until no move lowers the energy.

docs/research/2026-12-19-gpu-dithering.md has the survey, the reasons and the
measurements.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import sys
import time
from dataclasses import dataclass, replace
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from PIL import Image

# The eight neighbours, edge neighbours first. (dy, dx).
NEIGH = [(0, 1), (0, -1), (1, 0), (-1, 0), (1, 1), (1, -1), (-1, 1), (-1, -1)]
# The 3 x 3 patch a toggle changes under a print model: the centre, then NEIGH.
PATCH = [(0, 0)] + NEIGH


@dataclass
class Params:
    # Viewing: a 203 dpi head read in the hand.
    dpi: float = 203.0
    distance_cm: float = 30.0
    luminance: float = 11.0  # cd/m2, in Nasanen's formula
    eye_radius: int = 10  # the eye filter is cut off at this many dots
    # Dot gain: the share of a white dot that one black edge-neighbour covers.
    # 0 is a perfect square dot.
    gain: float = 0.025
    # Weight of the dots-as-placed view against the dots-as-printed view.
    placed_weight: float = 1.0
    # Structure filter: a difference of Gaussians, weighted by the photo's
    # local contrast (max - min over 3 x 3) to the power detail_power.
    detail_sigma: tuple = (0.5, 1.5)
    detail_radius: int = 4
    detail_weight: float = 0.0
    detail_power: float = 1.0
    # Unsharp mask on the target: t + sharpen * (t - Gaussian(t)).
    sharpen: float = 0.5
    sharpen_sigma: float = 0.7
    # Contour filters (see flow_kernel) and the structure tensor behind them.
    flow_directions: int = 4
    flow_weight: float = 0.0
    flow_along: float = 2.0
    flow_across: tuple = (0.5, 1.5)
    flow_pre: float = 0.7
    flow_rho: float = 1.5
    flow_knee: float = 0.1
    # Feature lift (see Lattice.lift). face_lift applies inside face boxes,
    # when the caller has them, for faces up to face_max dots wide.
    lift: float = 0.0
    lift_sigma: float = 3.0
    lift_knee: float = 0.05
    face_lift: float = 0.5
    face_max: float = 160.0
    # The extremes (see Lattice.extremes). Where the photo is not pure paper
    # white or solid black, the target is held between the tones of
    # floor_density dots and floor_density holes by a soft knee, with
    # triangular noise of peak `dither` under it.
    knee: bool = True
    knee_first: bool = True
    floor_density: float = 0.005
    knee_width: float = 0.005
    dither: float = 0.0
    pure_floor: tuple = (0.003, 0.010)
    # Lone holes: the cost of a white dot with four black edge-neighbours,
    # in units of the eye filter's energy, where the dot density passes
    # hole_from. 0 leaves holes alone.
    hole_weight: float = 0.0
    hole_from: tuple = (0.70, 0.85)
    # The search.
    # The seed's thresholds: "blue" (a 64 x 64 void-and-cluster table, tiled)
    # or "white" (the hash).
    seed_mask: str = "blue-shift"
    # Swaps only where the target density is this near 0 or 1 (see search).
    conserve: float = 0.06
    # (g_lo, g_hi, weight of g_hi): score against two printers. () = off.
    robust: tuple = (0.0, 0.05, 0.2)
    search_passes: int = 200
    nms_radius: int = 2
    pick: str = "best"
    anneal_passes: int = 200
    anneal_temp: float = 0.07
    anneal_power: float = 1.0
    # Swaps reach this many dots (1 = the eight neighbours).
    swap_radius: int = 1
    seed: int = 1


def pick_device(name: str | None = None) -> torch.device:
    if name:
        return torch.device(name)
    if torch.backends.mps.is_available():
        return torch.device("mps")
    if torch.cuda.is_available():
        return torch.device("cuda")
    return torch.device("cpu")


def sync(dev: torch.device) -> None:
    if dev.type == "mps":
        torch.mps.synchronize()
    elif dev.type == "cuda":
        torch.cuda.synchronize()


def eye_kernel(p: Params) -> np.ndarray:
    """Nasanen's contrast sensitivity, H(f) = exp(-f / (c ln L + d)) with f in
    cycles per degree, as a point spread function sampled on the dot grid:
    h(r) is proportional to (A^2 + r^2)^(-3/2), A in dots. Tapered to zero over
    the last dot, as Mao et al. (2017) cut it, and normalised to sum 1."""
    f0 = 0.525 * math.log(p.luminance) + 3.91
    dots_per_degree = p.dpi * (p.distance_cm / 2.54) * math.pi / 180.0
    a = dots_per_degree / (2.0 * math.pi * f0)
    n = p.eye_radius
    y, x = np.mgrid[-n - 1 : n + 2, -n - 1 : n + 2].astype(np.float64)
    r = np.sqrt(x * x + y * y)
    h = (a * a + r * r) ** -1.5
    h *= np.clip(n + 1 - r, 0.0, 1.0)
    h = h[1:-1, 1:-1]
    return h / h.sum()


def gauss(sigma: float, radius: int) -> np.ndarray:
    y, x = np.mgrid[-radius : radius + 1, -radius : radius + 1].astype(np.float64)
    g = np.exp(-(x * x + y * y) / (2 * sigma * sigma))
    return g / g.sum()


def detail_kernel(p: Params) -> np.ndarray:
    if p.detail_sigma[1] <= 0:
        return gauss(p.detail_sigma[0], p.detail_radius)
    return gauss(p.detail_sigma[0], p.detail_radius) - gauss(p.detail_sigma[1], p.detail_radius)


def flow_kernel(p: Params, i: int) -> np.ndarray:
    """The filter for contours running at angle pi * i / directions: smooth
    along the contour, a difference of Gaussians across it. Error that stays
    after averaging along a contour is error in the contour itself."""
    a = math.pi * i / p.flow_directions
    r = p.detail_radius
    y, x = np.mgrid[-r : r + 1, -r : r + 1].astype(np.float64)
    u = x * math.cos(a) + y * math.sin(a)  # along
    v = -x * math.sin(a) + y * math.cos(a)  # across
    along = np.exp(-u * u / (2 * p.flow_along**2))
    k = []
    for s in p.flow_across:
        g = along * np.exp(-v * v / (2 * s * s))
        k.append(g / g.sum())
    return k[0] - k[1]


def corner_gain(edge: float) -> float:
    """The share of a white dot a black diagonal neighbour covers, for the
    round dot whose edge share is `edge` (Pappas and Neuhoff's circular dot).
    Zero until the dot's radius passes 1/sqrt(2) of the pitch."""
    if edge <= 0:
        return 0.0
    lo, hi = 0.5, 1.2
    seg = lambda r: r * r * math.acos(0.5 / r) - 0.5 * math.sqrt(r * r - 0.25)
    for _ in range(60):
        mid = (lo + hi) / 2
        if seg(mid) < edge:
            lo = mid
        else:
            hi = mid
    r = (lo + hi) / 2
    if r <= math.sqrt(0.5):
        return 0.0
    # Area of the disc of radius r centred (0, 0) inside x > 0.5, y > 0.5.
    n = 400
    xs = np.linspace(0.5, 1.5, n, endpoint=False) + 0.5 / n
    yy = np.sqrt(np.clip(r * r - xs * xs, 0, None))
    return float(np.clip(yy - 0.5, 0, None).sum() / n)


def hash_noise(h: int, w: int, seed: int) -> np.ndarray:
    """A fixed integer hash of (x, y, seed) to [0, 1): the method's only
    randomness. Plain uint32 arithmetic, so a shader can repeat it."""
    y, x = np.mgrid[0:h, 0:w].astype(np.uint32)
    with np.errstate(over="ignore"):
        v = x * np.uint32(374761393) + y * np.uint32(668265263) + np.uint32(seed) * np.uint32(2246822519)
        v = (v ^ (v >> np.uint32(13))) * np.uint32(1274126177)
        v = v ^ (v >> np.uint32(16))
    return v.astype(np.float64) / 4294967296.0


_MASKS: dict = {}


def blue_mask(n: int = 64, sigma: float = 1.5, seed: int = 1) -> np.ndarray:
    """An n x n blue-noise threshold array in (0, 1), by void-and-cluster
    (Ulichney 1993), periodic. Thresholding a flat tone against it gives an
    even scatter of dots at that tone. A fixed table: a shader reads it as a
    texture."""
    key = (n, sigma, seed)
    if key in _MASKS:
        return _MASKS[key]
    ax = np.minimum(np.arange(n), n - np.arange(n)).astype(np.float64)
    kern = np.exp(-(ax[:, None] ** 2 + ax[None, :] ** 2) / (2 * sigma * sigma))
    fk = np.fft.rfft2(kern)

    def field(b):
        return np.fft.irfft2(np.fft.rfft2(b) * fk, s=(n, n))

    def put(e, i, sign):
        e += sign * np.roll(np.roll(kern, i // n, 0), i % n, 1)

    b = (hash_noise(n, n, seed + 7) < 0.1).astype(np.float64)
    e = field(b)
    while True:
        i = int(np.argmax(np.where(b > 0, e, -np.inf)))  # tightest cluster
        b.flat[i] = 0
        put(e, i, -1)
        j = int(np.argmin(np.where(b > 0, np.inf, e)))  # largest void
        b.flat[j] = 1
        put(e, j, 1)
        if i == j:
            break
    ones = int(b.sum())
    rank = np.zeros(n * n, dtype=np.int64)
    b1, e1 = b.copy(), e.copy()
    for r in range(ones - 1, -1, -1):
        i = int(np.argmax(np.where(b1 > 0, e1, -np.inf)))
        b1.flat[i] = 0
        put(e1, i, -1)
        rank[i] = r
    for r in range(ones, n * n):
        i = int(np.argmin(np.where(b > 0, np.inf, e)))
        b.flat[i] = 1
        put(e, i, 1)
        rank[i] = r
    _MASKS[key] = ((rank.reshape(n, n) + 0.5) / (n * n)).astype(np.float32)
    return _MASKS[key]


def shift(v: torch.Tensor, dy: int, dx: int) -> torch.Tensor:
    """out[y, x] = v[y + dy, x + dx], zero outside. v is [..., H, W]."""
    h, w = v.shape[-2:]
    n = max(abs(dy), abs(dx), 1)
    pad = F.pad(v, (n, n, n, n))
    return pad[..., n + dy : n + dy + h, n + dx : n + dx + w]


class Lattice:
    def __init__(self, params: Params | None = None, device: torch.device | None = None):
        self.p = params or Params()
        self.dev = device or pick_device()
        p = self.p
        t = lambda a: torch.tensor(a, dtype=torch.float32, device=self.dev)
        eye = eye_kernel(p)
        # The structure filters: the round one, then one per contour direction.
        # Either may be switched off by a weight of 0.
        self.use_detail = p.detail_weight > 0
        self.n_flow = p.flow_directions if p.flow_weight > 0 else 0
        struct = ([detail_kernel(p)] if self.use_detail else []) + [flow_kernel(p, i) for i in range(self.n_flow)]
        self.n_st = len(struct)
        if not struct:
            struct = [np.zeros((2 * p.detail_radius + 1,) * 2)]
        self.k_eye = t(eye)[None, None]
        self.k_st = t(np.stack(struct))[:, None]  # [C, 1, n, n]
        self.pad = [p.eye_radius, p.detail_radius]

        # Q[m, n]: a filter's autocorrelation at PATCH[m] - PATCH[n].
        def auto(kern):
            r = kern.shape[0] // 2
            full = np.zeros((2 * r + 5, 2 * r + 5))
            full[2:-2, 2:-2] = kern
            ac = lambda dy, dx: float((full * np.roll(np.roll(full, dy, 0), dx, 1)).sum())
            return np.array([[ac(a[0] - b[0], a[1] - b[1]) for b in PATCH] for a in PATCH])

        self.q_eye = t(auto(eye))
        self.q_st = t(np.stack([auto(k) for k in struct]))  # [C, 9, 9]
        self.gain = [p.gain] * 4 + [corner_gain(p.gain)] * 4
        self.curve = self.calibrate() if p.gain > 0 else None

    # --- the print model -------------------------------------------------
    def cover(self, x: torch.Tensor, a: list) -> torch.Tensor:
        """prod over neighbours of (1 - a_m x[+m]): the share of a white dot
        its neighbours leave uncovered."""
        out = torch.ones_like(x)
        for (dy, dx), am in zip(NEIGH, a):
            if am:
                out = out * (1 - am * shift(x, dy, dx))
        return out

    def calibrate(self) -> torch.Tensor:
        """The tone curve of the method's own texture: flat patches at 33 dot
        densities are dithered as placed (no gain), then printed through the
        model. Returns the printed darkness of each density, rising."""
        n, side, cols = 33, 48, 6
        ideal = Lattice(replace(self.p, gain=0.0, knee=False, dither=0.0), self.dev)
        img = np.zeros((side * cols, side * cols), dtype=np.float32)
        for i in range(n):
            y, x = divmod(i, cols)
            img[y * side : (y + 1) * side, x * side : (x + 1) * side] = 255.0 * (1 - i / (n - 1))
        dots = torch.tensor(ideal.run(img), dtype=torch.float32, device=self.dev)
        ink = 1 - (1 - dots) * self.cover(dots, self.gain)
        tone = []
        for i in range(n):
            y, x = divmod(i, cols)
            tone.append(float(ink[y * side + 8 : (y + 1) * side - 8, x * side + 8 : (x + 1) * side - 8].mean()))
        tone[0], tone[-1] = 0.0, 1.0
        for i in range(1, n):
            tone[i] = max(tone[i], tone[i - 1])
        return torch.tensor(tone, dtype=torch.float32, device=self.dev)

    def tone(self, d: float) -> float:
        """The darkness that dot density d prints as: the curve, read."""
        if self.curve is None:
            return d
        c = self.curve
        n = len(c) - 1
        i = min(int(d * n), n - 1)
        f = d * n - i
        return float(c[i] * (1 - f) + c[i + 1] * f)

    def density(self, t: torch.Tensor) -> torch.Tensor:
        """The dot density that prints as darkness t: the curve, inverted."""
        if self.curve is None:
            return t
        c = self.curve
        n = len(c) - 1
        idx = torch.searchsorted(c, t.clamp(0, 1).contiguous()).clamp(1, n)
        lo, hi = c[idx - 1], c[idx]
        frac = ((t - lo) / (hi - lo).clamp_min(1e-9)).clamp(0, 1)
        return (idx - 1 + frac) / n

    # --- the energy ------------------------------------------------------
    def fields(self, x: torch.Tensor):
        """For each print model: (cover, [k_c * e for each filter c])."""
        out = []
        for v, a, target in self.views:
            cov = self.cover(x, a)
            e = (1 - (1 - x) * cov) - target
            fe = F.conv2d(e[None, None], self.k_eye, padding=self.pad[0])[0, 0]
            fs = F.conv2d(e[None, None], self.k_st, padding=self.pad[1])[0] if self.n_st else None
            out.append((cov, (fe, fs)))
        return out

    def energy_map(self, fl) -> torch.Tensor:
        """Energy per pixel; its sum is E."""
        d = 0
        for (v, _, _), (_, fc) in zip(self.views, fl):
            d = d + v * fc[0] * fc[0]
            if self.n_st:
                d = d + v * (self.w * fc[1] * fc[1]).sum(0)
        return d

    def holes(self, x: torch.Tensor):
        """Lone holes. Returns (energy per pixel, the change in that energy if
        each pixel alone were toggled)."""
        h = self.hole
        n4 = sum(shift(x, dy, dx) for dy, dx in NEIGH[:4])
        white = 1 - x
        lone = h * white * (n4 == 4)
        near = h * white * (n4 == 3)  # one more black neighbour makes it lone
        s_lone = sum(shift(lone, dy, dx) for dy, dx in NEIGH[:4])
        s_near = sum(shift(near, dy, dx) for dy, dx in NEIGH[:4])
        tog = torch.where(x > 0, h * (n4 == 4) - s_lone, s_near - lone)
        return lone, tog

    def gradient(self, x: torch.Tensor, fl, patches: bool = False):
        """dE/dx. With patches, also the second-order cost of a toggle and the
        covers, for the search."""
        grad = 0
        second = 0
        cov_mix = 0
        for (v, a, _), (cov, fc) in zip(self.views, fl):
            g = 2 * F.conv2d(fc[0][None, None], self.k_eye, padding=self.pad[0])[0, 0]
            if self.n_st:
                g = g + 2 * F.conv2d((self.w * fc[1])[None], self.k_st.transpose(0, 1), padding=self.pad[1])[0, 0]
            u = (1 - x) * cov
            ug = u * g
            gr = g * cov
            d = [cov] if patches else None
            for (dy, dx), am in zip(NEIGH, a):
                if am:
                    s = am / (1 - am * x)
                    gr = gr + s * shift(ug, dy, dx)
                    if patches:
                        d.append(s * shift(u, dy, dx))
                elif patches:
                    d.append(None)
            grad = grad + v * gr
            if patches:
                live = [i for i, di in enumerate(d) if di is not None]
                dm = torch.stack([d[i] for i in live])
                idx = torch.tensor(live, device=self.dev)
                q0 = self.q_eye[idx][:, idx]
                q1 = self.q_st[:, idx][:, :, idx]
                s0 = torch.einsum("mhw,mn,nhw->hw", dm, q0, dm)
                second = second + v * s0
                if self.n_st:
                    s1 = torch.einsum("mhw,cmn,nhw->chw", dm, q1, dm)
                    second = second + v * (self.w * s1).sum(0)
                cov_mix = cov_mix + v * cov
        return (grad, second, cov_mix) if patches else grad

    # --- the stages ------------------------------------------------------
    def setup(self, lum: np.ndarray, faces: list | None = None) -> None:
        p = self.p
        t = torch.tensor(1.0 - lum.astype(np.float32) / 255.0, device=self.dev)
        t0 = t
        if p.sharpen > 0:
            g = torch.tensor(gauss(p.sharpen_sigma, 4), dtype=torch.float32, device=self.dev)[None, None]
            blur = F.conv2d(F.pad(t[None, None], (4, 4, 4, 4), mode="replicate"), g)[0, 0]
            t = t + p.sharpen * (t - blur)
            if not p.knee:
                t = t.clamp(0, 1)
        # The knee comes before the lift: a feature a few dots wide that the
        # lift makes solid is not a swath, and holes in it cost legibility.
        if p.knee and p.knee_first:
            t = self.lift(t0, self.extremes(t0, t), faces or []).clamp(0, 1)
        else:
            t = self.lift(t0, t, faces or [])
            t = self.extremes(t0, t) if p.knee else t.clamp(0, 1)
        self.t = t
        h, w = t.shape
        tp = F.pad(t[None, None], (1, 1, 1, 1), mode="replicate")
        hi = F.max_pool2d(tp, 3, stride=1)
        lo = -F.max_pool2d(-tp, 3, stride=1)
        c = (hi - lo)[0, 0]
        ws = ([(p.detail_weight * c.pow(p.detail_power))[None]] if self.use_detail else []) + ([self.flow(t0)] if self.n_flow else [])
        self.w = torch.cat(ws) if ws else None
        self.noise = torch.tensor(hash_noise(h, w, p.seed).astype(np.float32), device=self.dev)
        # Two views of the same dots. As printed: through the dot-gain model,
        # against the photo. As placed: the bare dots, against the density
        # that prints as the photo. With no gain the two are one.
        if p.gain > 0:
            self.placed = self.density(t)
            self.views = [(p.placed_weight, [0.0] * 8, self.placed), (1 - p.placed_weight, self.gain, t)]
            self.views = [v for v in self.views if v[0] > 0]
            if p.robust:
                # Two printers, one target: the dots are scored as a head of
                # gain g_lo and as a head of gain g_hi would print them. Tone
                # falls between the two, and textures whose tone moves less
                # with gain score better.
                g_lo, g_hi, w_hi = p.robust
                gl = [g_lo] * 4 + [corner_gain(g_lo)] * 4 if g_lo > 0 else [0.0] * 8
                self.views = [(1 - w_hi, gl, t), (w_hi, [g_hi] * 4 + [corner_gain(g_hi)] * 4, t)]
        else:
            self.placed = t
            self.views = [(1.0, [0.0] * 8, t)]
        self.hole = None
        if p.hole_weight > 0:
            q = ((self.placed - p.hole_from[0]) / (p.hole_from[1] - p.hole_from[0])).clamp(0, 1)
            self.hole = p.hole_weight * float(self.q_eye[0, 0]) * q * q * (3 - 2 * q)

    def smooth(self, a: torch.Tensor, sigma: float) -> torch.Tensor:
        r = int(math.ceil(3 * sigma))
        g = torch.tensor(gauss(sigma, r)[r], dtype=torch.float32, device=self.dev)
        g = g / g.sum()
        a = F.pad(a[None, None], (r, r, r, r), mode="replicate")
        return F.conv2d(F.conv2d(a, g[None, None, None, :]), g[None, None, :, None])[0, 0]

    def lift(self, t0: torch.Tensor, t: torch.Tensor, faces: list) -> torch.Tensor:
        """Feature lift: add back the photo's local contrast at the scale of
        small features, so that a feature a few dots wide goes to solid black
        or clear white instead of a tint. Small differences are left alone
        (d^2 / (|d| + knee)). Inside a known face the scale follows the face
        and the amount rises as the face gets smaller."""
        p = self.p
        h, w = t.shape
        plan = {}  # sigma -> amount map
        if p.lift > 0:
            plan[p.lift_sigma] = torch.full_like(t, p.lift)
        yy = torch.arange(h, device=self.dev, dtype=torch.float32)[:, None]
        xx = torch.arange(w, device=self.dev, dtype=torch.float32)[None, :]
        for fx, fy, fw, fh in faces:
            if p.face_lift <= 0 or fw > p.face_max:
                continue
            sigma = float(min(max(round(fw / 12.0), 2), 5))
            amount = p.face_lift * min(max(48.0 / fw, 0.5), 2.0)
            # 1 inside the box grown by a quarter, falling to 0 over half a face.
            dx = ((xx - (fx + fw / 2)).abs() - 0.625 * fw).clamp_min(0) / (0.5 * fw)
            dy = ((yy - (fy + fh / 2)).abs() - 0.625 * fh).clamp_min(0) / (0.5 * fw)
            mask = (1 - (dx * dx + dy * dy).sqrt()).clamp(0, 1)
            base = plan.get(sigma, torch.zeros_like(t))
            plan[sigma] = torch.maximum(base, amount * mask)
        out = t
        for sigma, amount in plan.items():
            d = t0 - self.smooth(t0, sigma)
            out = out + amount * d * (d.abs() / (d.abs() + p.lift_knee))
        return out

    def present(self, a: torch.Tensor) -> torch.Tensor:
        """0..1: whether the photo holds anything at this extreme here. a is
        the distance from the extreme (darkness for white, lightness for
        black). Pixels near the extreme and away from strong edges are read
        over a Gaussian of sigma 4: their mean plus twice their deviation is
        compared with pure_floor. Flat paper white next to a black stroke
        reads 0."""
        p = self.p
        ap = F.pad(a[None, None], (2, 2, 2, 2), mode="replicate")
        rng = (F.max_pool2d(ap, 5, stride=1) + F.max_pool2d(-ap, 5, stride=1))[0, 0]
        w = ((a < 0.25) & (rng < 0.2)).float()
        b = self.smooth(a, 1.0)
        gw = self.smooth(w, 4.0)
        mu = self.smooth(w * b, 4.0) / gw.clamp_min(1e-6)
        var = (self.smooth(w * b * b, 4.0) / gw.clamp_min(1e-6) - mu * mu).clamp_min(0)
        q = ((mu + 2 * var.sqrt() - p.pure_floor[0]) / (p.pure_floor[1] - p.pure_floor[0])).clamp(0, 1)
        m = q * q * (3 - 2 * q)
        return torch.where(gw > 0.02, m, torch.zeros_like(m))

    def extremes(self, t0: torch.Tensor, s: torch.Tensor) -> torch.Tensor:
        """The soft knee. s is the target before any clipping; it may pass 0
        and 1 where the unsharp mask and the lift overshoot. Where the photo
        is pure white or solid black the target is clipped as before. Elsewhere
        it is mapped into (lo, hi), the tones that floor_density dots and
        floor_density holes print as, by a softplus at each end: rising
        everywhere, the identity away from the ends."""
        p = self.p
        lo, hi = self.tone(p.floor_density), self.tone(1 - p.floor_density)
        m = torch.where(s < 0.5, self.present(t0), self.present(1 - t0))
        if p.dither > 0:
            # Triangular noise, the sum of two hashes, fading out 0.12 from each end.
            h, w = s.shape
            tri = hash_noise(h, w, p.seed + 101) + hash_noise(h, w, p.seed + 202) - 1
            sc = s.clamp(0, 1)
            near = (1 - torch.minimum(sc, 1 - sc) / 0.12).clamp(0, 1)
            s = s + m * near * p.dither * torch.tensor(tri.astype(np.float32), device=self.dev)
        b = p.knee_width
        y = lo + b * F.softplus((s - lo) / b)
        y = hi - b * F.softplus((hi - y) / b)
        return (1 - m) * s.clamp(0, 1) + m * y

    def flow(self, t: torch.Tensor) -> torch.Tensor:
        """The weight of each contour filter at each pixel, [directions, H, W].
        The structure tensor of the photo gives the direction a contour runs
        and how strongly; each filter takes the contours near its direction."""
        p = self.p
        n = self.n_flow

        smooth = self.smooth
        b = F.pad(smooth(t, p.flow_pre)[None, None], (1, 1, 1, 1), mode="replicate")[0, 0]
        gx = (b[1:-1, 2:] - b[1:-1, :-2]) / 2
        gy = (b[2:, 1:-1] - b[:-2, 1:-1]) / 2
        jxx, jxy, jyy = smooth(gx * gx, p.flow_rho), smooth(gx * gy, p.flow_rho), smooth(gy * gy, p.flow_rho)
        # Eigenvalues l1 >= l2. The contour runs across the gradient.
        root = ((jxx - jyy).pow(2) + 4 * jxy * jxy).sqrt()
        strength = root.sqrt()  # sqrt(l1 - l2): the gradient's size where it has one direction
        strength = strength / (strength + p.flow_knee)
        # cos and sin of twice the tangent's angle.
        c2 = (jxx - jyy) / root.clamp_min(1e-12)
        s2 = (2 * jxy) / root.clamp_min(1e-12)
        out = []
        for i in range(n):
            a = math.pi * i / n
            member = (c2 * math.cos(2 * a) + s2 * math.sin(2 * a)).clamp_min(0)
            out.append(p.flow_weight * strength * member)
        return torch.stack(out)

    def seed(self) -> torch.Tensor:
        """One pass. A dot is black where the density that prints as
        the photo's tone exceeds a hashed threshold: white noise at the right
        tone, with no raster order."""
        if self.p.seed_mask == "white":
            return (self.placed > self.noise).float()
        h, w = self.placed.shape
        m = blue_mask(seed=self.p.seed)
        n = m.shape[0]
        if self.p.seed_mask == "blue-shift":
            # Each row of tiles is rolled sideways and each column of tiles
            # down by a hashed amount, so the tiling has no period.
            rng = np.random.default_rng(self.p.seed + 7)
            rows = [np.roll(np.tile(m, (1, -(-w // n))), int(rng.integers(n)), axis=1) for _ in range(-(-h // n))]
            big = np.concatenate(rows, axis=0)[:h, :w]
        else:
            big = np.tile(m, (-(-h // n), -(-w // n)))[:h, :w]
        tile = torch.tensor(big, device=self.dev)
        return (self.placed > tile).float()

    def search(self, x: torch.Tensor):
        p = self.p
        h, w = x.shape
        # Least squares under a filter of finite reach has a dead zone: below
        # a density near sum(h^2) a lone dot costs more than the tint it
        # carries, so the search removes it and a 1 % tone prints as paper.
        # Where the target density is within `conserve` of either end the
        # search may move dots but not add or remove them.
        tv = self.views[0][2]
        self.keep = ((tv < p.conserve) | (tv > 1 - p.conserve)) & (tv > 0) & (tv < 1) if p.conserve > 0 else None
        fl = self.fields(x)
        dens = self.energy_map(fl)
        if self.hole is not None:
            dens = dens + self.holes(x)[0]
        energy = float(dens.sum())
        ban = torch.zeros_like(x, dtype=torch.bool)
        # The autocorrelation between a dot and each neighbour, per pixel.
        q_swap = [self.q_eye[0, 1 + i] + ((self.w * self.q_st[:, 0, 1 + i, None, None]).sum(0) if self.n_st else 0) for i in range(8)]
        # Longer swaps, where every view is linear (no gain inside the search)
        # and the eye filter is the only filter: the cost of a swap needs only
        # the filter's autocorrelation at the swap's offset.
        moves = list(NEIGH)
        linear = all(not any(a) for _, a, _ in self.views) and not self.n_st
        if p.swap_radius > 1 and linear:
            ke = self.k_eye[0, 0].cpu().numpy().astype(np.float64)
            r = p.swap_radius
            for dy in range(-r, r + 1):
                for dx in range(-r, r + 1):
                    if max(abs(dy), abs(dx)) > 1 and dy * dy + dx * dx <= r * r + 1:
                        a0 = ke[max(dy, 0) : ke.shape[0] + min(dy, 0), max(dx, 0) : ke.shape[1] + min(dx, 0)]
                        a1 = ke[max(-dy, 0) : ke.shape[0] + min(-dy, 0), max(-dx, 0) : ke.shape[1] + min(-dx, 0)]
                        moves.append((dy, dx))
                        q_swap.append(float((a0 * a1).sum()))
        radius = max(p.nms_radius, p.swap_radius)
        moved_total = 0
        passes = 0
        stalled = 0
        trace = [energy]
        q00 = float(self.q_eye[0, 0])
        for it in range(p.anneal_passes + p.search_passes):
            passes += 1
            # Annealing: for the first anneal_passes a move may raise the
            # energy by about `temp`, which falls to zero. Greedy descent from
            # a threshold seed stops in a disordered texture; this lets the
            # dots settle into a more even one first.
            temp = p.anneal_temp * q00 * (1 - it / p.anneal_passes) ** p.anneal_power if it < p.anneal_passes else 0.0
            grad, second, cov = self.gradient(x, fl, patches=True)
            s = 1 - 2 * x
            tog = s * grad + second
            # Swaps are scored without the hole term; the check below has it.
            best = tog + self.holes(x)[1] if self.hole is not None else tog
            if self.keep is not None:
                # Near the ends only swaps: the dot count stays what the seed gave.
                best = torch.where(self.keep, torch.full_like(best, 1e9), best)
            kind = torch.zeros_like(x, dtype=torch.int64)
            for i, (dy, dx) in enumerate(moves):
                other = shift(x, dy, dx)
                inside = shift(torch.ones_like(x), dy, dx)
                cross = 2 * cov * shift(cov, dy, dx) * q_swap[i]
                sw = tog + shift(tog, dy, dx) - cross
                ok = (other != x) & (inside > 0)
                sw = torch.where(ok, sw, torch.full_like(sw, 1e9))
                better = sw < best
                best = torch.where(better, sw, best)
                kind = torch.where(better, torch.full_like(kind, i + 1), kind)
            jitter = torch.roll(self.noise, shifts=(7 * it + 3, 13 * it + 5), dims=(0, 1))
            score = best * (1 + 1e-3 * jitter)
            if p.pick == "random":
                # Any improving move may win its neighbourhood, not only the
                # steepest: the order of a random sequential sweep.
                score = torch.where(best < -1e-7, -1e-3 - jitter, torch.zeros_like(best))
            if self.hole is not None:
                # A move the check undid is left out for four passes.
                if it % 4 == 0:
                    ban = torch.zeros_like(ban)
                score = torch.where(ban, torch.zeros_like(score), score)
            if temp > 0:
                score = best + temp * torch.log(jitter.clamp_min(1e-6))
            k = 2 * radius + 1
            low = -F.max_pool2d(-score[None, None], k, stride=1, padding=radius)[0, 0]
            win = (score < -1e-7) & (score <= low)
            if not bool(win.any()):
                if temp > 0:
                    continue
                break  # no toggle or swap anywhere lowers the energy
            flip = win.clone()
            for i, (dy, dx) in enumerate(moves):
                flip = flip | (shift((win & (kind == i + 1)).float(), -dy, -dx) > 0)
            x2 = torch.where(flip, 1 - x, x)
            fl2 = self.fields(x2)
            dens2 = self.energy_map(fl2)
            if self.hole is not None:
                dens2 = dens2 + self.holes(x2)[0]
            if temp > 0:
                x, fl, dens, energy = x2, fl2, dens2, float(dens2.sum())
                moved_total += int(win.sum())
                trace.append(energy)
                continue
            # Check each move against the true energy around it.
            vr = self.pad[0] // 2 + 2
            local = F.avg_pool2d((dens2 - dens)[None, None], 2 * vr + 1, stride=1, padding=vr)[0, 0]
            bad = win & (local >= 0)
            if bool(bad.any()):
                undo = bad.clone()
                for i, (dy, dx) in enumerate(moves):
                    undo = undo | (shift((bad & (kind == i + 1)).float(), -dy, -dx) > 0)
                x2 = torch.where(undo, x, x2)
                win = win & ~bad
                ban = ban | bad
                fl2 = self.fields(x2)
                dens2 = self.energy_map(fl2)
                if self.hole is not None:
                    dens2 = dens2 + self.holes(x2)[0]
            e2 = float(dens2.sum())
            if e2 < energy:
                x, fl, dens, energy = x2, fl2, dens2, e2
                moved_total += int(win.sum())
            else:
                # The moves interfered. Spread them out and try again.
                if radius >= 6:
                    stalled = int((best < -1e-7).sum())
                    break
                radius += 1
            trace.append(energy)
        return x, {"energy": energy, "moves": moved_total, "passes": passes, "trace": trace, "radius": radius, "stalled": stalled}

    def run(self, lum: np.ndarray, stats: dict | None = None, faces: list | None = None) -> np.ndarray:
        """lum: [H, W] luminance 0..255. faces: optional [x, y, w, h] boxes in
        dots. Returns uint8 [H, W], 1 = black dot."""
        self.setup(lum, faces)
        x = self.seed()
        if stats is not None:
            stats["energy_seed"] = float(self.energy_map(self.fields(x)).sum())
        x, info = self.search(x)
        if stats is not None:
            stats.update(info)
        return x.to("cpu").numpy().astype(np.uint8)


YUNET = Path(__file__).resolve().parent / "dev" / "portraits" / "yunet.onnx"


def find_faces(lum: np.ndarray, src: Path | None, mode: str) -> tuple[list, str]:
    """Face boxes [x, y, w, h] in dots, and where they came from. Optional:
    with none, the method runs on the photo alone.
      a JSON file      a list of boxes, from whatever found them upstream
      SRC.faces.json   the same, next to the input
      YuNet            if OpenCV is installed and the model file is present
                       (OpenCV Zoo face_detection_yunet, MIT licence)."""
    if mode == "off":
        return [], "off"
    if mode != "auto":
        return json.loads(Path(mode).read_text()), "file"
    if src is not None and src.with_suffix(".faces.json").exists():
        return json.loads(src.with_suffix(".faces.json").read_text()), "sidecar"
    model = Path(os.environ.get("LATTICE_YUNET", YUNET))
    if not model.exists():
        return [], "none"
    try:
        import cv2
    except ImportError:
        return [], "none"
    # Small faces are found more reliably on an enlarged copy.
    k = 3
    g = np.rint(lum).clip(0, 255).astype(np.uint8)
    big = cv2.resize(g, None, fx=k, fy=k, interpolation=cv2.INTER_CUBIC)
    det = cv2.FaceDetectorYN.create(str(model), "", (big.shape[1], big.shape[0]), 0.7, 0.3, 50)
    _, found = det.detect(np.repeat(big[:, :, None], 3, axis=2))
    boxes = [] if found is None else [[float(v) / k for v in f[:4]] for f in found]
    return boxes, "yunet"


def dither_file(engine: Lattice, src: Path, dst: Path, face_mode: str = "auto") -> float:
    lum = np.asarray(Image.open(src).convert("L"), dtype=np.float32)
    t0 = time.perf_counter()
    faces, origin = find_faces(lum, src, face_mode)
    find_ms = 1000 * (time.perf_counter() - t0)
    sync(engine.dev)
    t0 = time.perf_counter()
    stats = {}
    dots = engine.run(lum, stats, faces)
    sync(engine.dev)
    dt = time.perf_counter() - t0
    Image.fromarray(((1 - dots) * 255).astype(np.uint8), "L").convert("1", dither=Image.Dither.NONE).save(dst, optimize=True)
    print(
        f"{src.name}: {lum.shape[1]}x{lum.shape[0]} {dt * 1000:.0f} ms on {engine.dev.type}"
        f" (search passes {stats['passes']}, moves {stats['moves']}, faces {len(faces)} from {origin} in {find_ms:.0f} ms)"
    )
    return dt


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("src", help="IN.png, or IN_DIR with --batch")
    ap.add_argument("dst", help="OUT.png, or OUT_DIR with --batch")
    ap.add_argument("--batch", action="store_true", help="dither every *.png in IN_DIR into OUT_DIR")
    ap.add_argument("--device", default=None, help="mps, cuda or cpu; default: the GPU if there is one")
    ap.add_argument("--gain", type=float, default=None, help="dot gain: the share of a white dot one black edge-neighbour covers (default 0.035; 0 = square dots)")
    ap.add_argument("--faces", default="auto", help="auto (IN.faces.json, else YuNet if OpenCV and its model are present, else none), off, or a JSON file of [x, y, w, h] boxes in dots")
    a = ap.parse_args()
    params = Params()
    if a.gain is not None:
        params.gain = a.gain
    # Development: LATTICE_SET="name=value;name=value" overrides parameters.
    import ast
    import os

    for kv in filter(None, os.environ.get("LATTICE_SET", "").split(";")):
        k, v = kv.split("=", 1)
        assert hasattr(params, k), k
        setattr(params, k, ast.literal_eval(v))
    torch.manual_seed(0)
    engine = Lattice(params, pick_device(a.device))
    # One small run first, so the first image's time is not the GPU's start-up.
    engine.run(np.full((32, 32), 128, dtype=np.float32))
    if a.batch:
        out = Path(a.dst)
        out.mkdir(parents=True, exist_ok=True)
        files = sorted(Path(a.src).glob("*.png"))
        if not files:
            sys.exit(f"no *.png in {a.src}")
        total = sum(dither_file(engine, f, out / f.name, a.faces) for f in files)
        print(f"{len(files)} images, {total * 1000:.0f} ms")
    else:
        dither_file(engine, Path(a.src), Path(a.dst), a.faces)


if __name__ == "__main__":
    main()
