"""Development harness for Lattice: builds the dev images, runs the repo's
Atkinson and DBS (through baseline.mjs, the shipped code) and Lattice, measures
them, and writes side-by-side sheets.

    uv run --with torch --with numpy --with pillow --with scikit-image \
        python tools/gpu-dither/dev.py [--only NAME] [--no-sheets]

Inputs go to tools/gpu-dither/dev/, results to tools/gpu-dither/out/.

The measurements here are deliberately not the optimiser's own energy:
the eye is a Gaussian (not Nasanen), and the print is Pappas and Neuhoff's
round dot rendered at 8 x 8 samples per dot (not the product form).
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import dither as lattice  # noqa: E402

DEV = HERE / "dev"
OUT = HERE / "out"
REPO = HERE.parent.parent
PROOF_RADIUS = 0.62


# --- dev images ------------------------------------------------------------
def luminance(img: Image.Image) -> np.ndarray:
    a = np.asarray(img.convert("RGB"), dtype=np.float64)
    return 0.299 * a[..., 0] + 0.587 * a[..., 1] + 0.114 * a[..., 2]


def scaled(img: Image.Image, width: int) -> Image.Image:
    lum = Image.fromarray(np.clip(np.rint(luminance(img)), 0, 255).astype(np.uint8), "L")
    h = round(img.height * width / img.width)
    return lum.resize((width, h), Image.Resampling.LANCZOS)


def font(size: int) -> ImageFont.FreeTypeFont:
    for path in ("/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/Supplemental/Arial.ttf"):
        if Path(path).exists():
            return ImageFont.truetype(path, size)
    return ImageFont.load_default(size)


def make_inputs() -> None:
    DEV.mkdir(exist_ok=True)
    bath = Image.open(REPO / "tools/photos/bath.jpg")
    scaled(bath, 384).save(DEV / "bath-384.png")
    scaled(bath, 576).save(DEV / "bath-576.png")

    # Ramp: a full horizontal ramp, then steps of 1/16.
    w, h = 576, 240
    x = np.linspace(255, 0, w)
    ramp = np.tile(x, (h, 1))
    steps = np.tile(np.repeat(np.linspace(255, 0, 16), w // 16), (80, 1))
    Image.fromarray(np.rint(np.vstack([ramp, steps])).astype(np.uint8), "L").save(DEV / "ramp.png")

    # Flat greys, for texture: 16 patches, 96 x 96.
    levels = [8, 16, 32, 48, 64, 96, 112, 128, 144, 160, 192, 208, 224, 240, 247, 251]
    tiles = [np.full((96, 96), v, dtype=np.uint8) for v in levels]
    rows = [np.hstack(tiles[i : i + 4]) for i in range(0, 16, 4)]
    Image.fromarray(np.vstack(rows), "L").save(DEV / "flats.png")

    # Text and line art: black on white, white on black, grey on grey, hairlines.
    img = Image.new("L", (576, 520), 255)
    d = ImageDraw.Draw(img)
    y = 8
    for size in (28, 20, 14, 11, 9):
        d.text((10, y), f"Facsimile {size}px: the quick brown fox 0123456789", font=font(size), fill=0)
        y += size + 8
    d.rectangle((0, y, 575, y + 70), fill=0)
    d.text((10, y + 6), "White on black 20px: jumps over", font=font(20), fill=255)
    d.text((10, y + 36), "the lazy dog, 12px: Pack my box with five dozen liquor jugs", font=font(12), fill=255)
    y += 80
    d.rectangle((0, y, 575, y + 70), fill=150)
    d.text((10, y + 6), "Dark grey on grey 20px", font=font(20), fill=70)
    d.text((300, y + 6), "Light on grey 20px", font=font(20), fill=225)
    d.text((10, y + 40), "Grey 12px: Sphinx of black quartz, judge my vow", font=font(12), fill=60)
    y += 84
    for i in range(12):  # a fan of 1-dot lines
        ang = np.radians(i * 7.5)
        d.line((20, y + 150, 20 + 220 * np.cos(ang), y + 150 - 220 * np.sin(ang) * 0.65), fill=0, width=1)
    for i in range(6):  # grey hairlines on white, 1 dot wide
        d.line((270, y + 10 + i * 12, 560, y + 14 + i * 14), fill=40 + i * 35, width=1)
    for i, wd in enumerate((1, 2, 3)):
        d.ellipse((290 + i * 90, y + 95, 350 + i * 90, y + 155), outline=0, width=wd)
    img.save(DEV / "text.png")

    # Zone plate: every frequency and orientation, to show aliasing and moire.
    n = 384
    yy, xx = np.mgrid[0:n, 0:n] - n / 2
    zp = 127.5 + 110 * np.cos(np.pi * (xx * xx + yy * yy) / (2.2 * n))
    Image.fromarray(np.rint(zp).astype(np.uint8), "L").save(DEV / "zoneplate.png")

    # Photos that ship with scikit-image.
    try:
        from skimage import data

        for name, width in (("astronaut", 576), ("camera", 384), ("coffee", 576), ("cat", 384)):
            scaled(Image.fromarray(getattr(data, name)()), width).save(DEV / f"{name}-{width}.png")
    except Exception as exc:  # the photos are extra; the rest still runs
        print(f"skimage photos skipped: {exc}")


# --- baselines -------------------------------------------------------------
def baseline(method: str, lum: np.ndarray) -> tuple[np.ndarray, float]:
    h, w = lum.shape
    t0 = time.perf_counter()
    res = subprocess.run(
        ["node", str(HERE / "baseline.mjs"), method, str(w), str(h)],
        input=lum.astype(np.uint8).tobytes(),
        capture_output=True,
        check=True,
    )
    ms = float(res.stderr.decode().split()[-2])
    return np.frombuffer(res.stdout, dtype=np.uint8).reshape(h, w).copy(), ms


# --- measurements ----------------------------------------------------------
def gauss1d(sigma: float) -> torch.Tensor:
    r = max(1, int(np.ceil(4 * sigma)))
    x = torch.arange(-r, r + 1, dtype=torch.float64)
    g = torch.exp(-x * x / (2 * sigma * sigma))
    return g / g.sum()


def blur(a: torch.Tensor, sigma: float) -> torch.Tensor:
    g = gauss1d(sigma)
    r = len(g) // 2
    a = F.pad(a[None, None], (r, r, r, r), mode="replicate")
    a = F.conv2d(a, g[None, None, None, :])
    return F.conv2d(a, g[None, None, :, None])[0, 0]


def printed(dots: np.ndarray, radius: float, ss: int = 8, raw: bool = False) -> torch.Tensor:
    """Darkness per dot site (0..1) when every black dot is a disc of the
    given radius, in pitches. radius 0 means ideal square dots. Rendered at
    ss x ss samples per site: the union of the discs, box-averaged."""
    b = torch.tensor(dots, dtype=torch.float64)
    if radius <= 0 and not raw:
        return b
    radius = max(radius, 1e-9)
    h, w = b.shape
    c = (torch.arange(ss, dtype=torch.float64) + 0.5) / ss - 0.5
    ink = torch.zeros(h, w, ss, ss, dtype=torch.bool)
    pad = F.pad(b, (2, 2, 2, 2))
    for dy in range(-2, 3):
        for dx in range(-2, 3):
            # Is sample (cy, cx) of this site inside the disc centred at the
            # neighbour (dy, dx)?
            d2 = (c[:, None] - dy) ** 2 + (c[None, :] - dx) ** 2
            inside = d2 <= radius * radius
            if dy == 0 and dx == 0:
                inside = torch.ones_like(inside)  # a dot always covers its own site
            if not bool(inside.any()):
                continue
            nb = pad[2 + dy : 2 + dy + h, 2 + dx : 2 + dx + w] > 0
            ink |= nb[:, :, None, None] & inside[None, None]
    if raw:
        return ink.permute(0, 2, 1, 3).reshape(h * ss, w * ss).double()
    return ink.double().mean(dim=(2, 3))


def proof(dots: np.ndarray, radius: float, scale: int = 3) -> np.ndarray:
    """A picture of the simulated print, `scale` pixels per dot: round dots of
    the given radius, drawn at 4 x that and box-averaged. uint8, 255 = white."""
    ink = printed(dots, radius, ss=scale * 4, raw=True)
    grey = F.avg_pool2d(ink[None, None], 4)[0, 0]
    return np.rint((1 - grey.numpy()) * 255).astype(np.uint8)


def ssim_map(a: torch.Tensor, b: torch.Tensor, sigma: float = 1.5) -> torch.Tensor:
    c1, c2 = 0.01**2, 0.03**2
    ma, mb = blur(a, sigma), blur(b, sigma)
    va = blur(a * a, sigma) - ma * ma
    vb = blur(b * b, sigma) - mb * mb
    cov = blur(a * b, sigma) - ma * mb
    return ((2 * ma * mb + c1) * (2 * cov + c2)) / ((ma * ma + mb * mb + c1) * (va + vb + c2))


def grad(a: torch.Tensor):
    p = F.pad(a[None, None], (1, 1, 1, 1), mode="replicate")[0, 0]
    return (p[1:-1, 2:] - p[1:-1, :-2]) / 2, (p[2:, 1:-1] - p[:-2, 1:-1]) / 2


def measure(lum: np.ndarray, dots: np.ndarray) -> dict:
    t = torch.tensor(1 - lum / 255.0, dtype=torch.float64)
    out = {}
    # Radii: 0 = ideal; 0.60 and 0.72 pitches = moderate and heavy dot gain.
    # (0.5 * sqrt(2) = 0.707 is the smallest disc that blackens a solid area.)
    for tag, radius in (("ideal", 0.0), ("gain60", 0.60), ("gain72", 0.72)):
        p = printed(dots, radius)
        e = p - t
        # Eye-filtered error, RMS, as a percentage of full scale.
        for s in (1.0, 1.5, 2.5):
            out[f"hvs{s}_{tag}"] = 100 * float(blur(e, s).pow(2).mean().sqrt())
        # Tone: error of the local mean over a wide window.
        out[f"tone_{tag}"] = 100 * float(blur(e, 8.0).abs().mean())
        out[f"mean_{tag}"] = 100 * float(e.mean())
        # Structure: SSIM of the eye-blurred print against the equally
        # blurred photo, and how much of the photo's gradient survives.
        pb, tb = blur(p, 1.2), blur(t, 1.2)
        out[f"ssim_{tag}"] = float(ssim_map(pb, tb).mean())
        gx, gy = grad(blur(t, 1.0))
        px, py = grad(blur(p, 1.0))
        num = float((gx * px + gy * py).sum())
        out[f"edge_corr_{tag}"] = num / float(((gx * gx + gy * gy).sum() * (px * px + py * py).sum()).sqrt())
    b = torch.tensor(dots, dtype=torch.float64)
    # Isolated dots: a single white dot in black tends to fill in on a thermal
    # head, a single black dot in white may not fire fully.
    nb = F.conv2d(F.pad(b[None, None], (1, 1, 1, 1), mode="replicate"), torch.ones(1, 1, 3, 3, dtype=torch.float64))[0, 0]
    out["lone_white_pct"] = 100 * float(((b == 0) & (nb == 8)).double().mean())
    out["lone_black_pct"] = 100 * float(((b == 1) & (nb == 1)).double().mean())
    out["black_pct"] = 100 * float(b.mean())
    return out


def texture(dots: np.ndarray, tile: int = 96) -> dict:
    """For flats.png: per patch, the share of the pattern's power below
    1/8 cycle per dot (graininess the eye sees) and the anisotropy of the
    spectrum (worms and stripes). Lower is better for both."""
    res = {}
    fy = np.fft.fftfreq(tile)[:, None]
    fx = np.fft.fftfreq(tile)[None, :]
    fr = np.sqrt(fx * fx + fy * fy)
    ang = np.arctan2(fy, fx) % np.pi
    low, aniso = [], []
    for ty in range(4):
        for tx in range(4):
            p = dots[ty * tile + 8 : (ty + 1) * tile - 8, tx * tile + 8 : (tx + 1) * tile - 8].astype(np.float64)
            g = p.mean()
            if g <= 0 or g >= 1:
                low.append(0.0)
                aniso.append(0.0)
                continue
            full = np.zeros((tile, tile))
            full[: p.shape[0], : p.shape[1]] = p - g
            ps = np.abs(np.fft.fft2(full)) ** 2
            ps[0, 0] = 0
            low.append(float(ps[fr < 0.125].sum() / ps.sum()))
            # Anisotropy: spread of the power across 8 orientation bins,
            # within the annulus that holds most of the pattern's energy.
            ring = (fr > 0.05) & (fr < 0.5)
            bins = np.array([ps[ring & (ang >= k * np.pi / 8) & (ang < (k + 1) * np.pi / 8)].sum() for k in range(8)])
            aniso.append(float(bins.std() / bins.mean()))
    res["tex_low_mean"] = float(np.mean(low))
    res["tex_low_max"] = float(np.max(low))
    res["tex_aniso_mean"] = float(np.mean(aniso))
    res["tex_aniso_max"] = float(np.max(aniso))
    return res


# --- sheets ----------------------------------------------------------------
def sheet(name: str, lum: np.ndarray, results: dict, scale: int = 3) -> None:
    h, w = lum.shape
    cols = [("photo", np.rint(lum).astype(np.uint8))] + [(k, ((1 - v) * 255).astype(np.uint8)) for k, v in results.items()]
    gap, top = 12, 28
    img = Image.new("L", (len(cols) * (w * scale + gap) + gap, h * scale + top + gap), 255)
    d = ImageDraw.Draw(img)
    for i, (label, a) in enumerate(cols):
        x = gap + i * (w * scale + gap)
        d.text((x, 6), label, font=font(16), fill=0)
        img.paste(Image.fromarray(a, "L").resize((w * scale, h * scale), Image.Resampling.NEAREST), (x, top))
    img.save(OUT / f"{name}-compare.png", optimize=True)
    # The same, as a simulated print with round dots of radius 0.62 pitches.
    img = Image.new("L", (len(cols) * (w * scale + gap) + gap, h * scale + top + gap), 255)
    d = ImageDraw.Draw(img)
    for i, (label, a) in enumerate(cols):
        x = gap + i * (w * scale + gap)
        d.text((x, 6), label if i == 0 else f"{label}, simulated print (dot radius {PROOF_RADIUS})", font=font(16), fill=0)
        if i == 0:
            tile = Image.fromarray(a, "L").resize((w * scale, h * scale), Image.Resampling.NEAREST)
        else:
            tile = Image.fromarray(proof(results[label], PROOF_RADIUS, scale), "L")
        img.paste(tile, (x, top))
    img.save(OUT / f"{name}-printed.png", optimize=True)
    for label, a in cols[1:]:
        Image.fromarray(a, "L").convert("1", dither=Image.Dither.NONE).save(OUT / f"{name}-{label}.png", optimize=True)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default=None)
    ap.add_argument("--no-sheets", action="store_true")
    ap.add_argument("--no-inputs", action="store_true")
    a = ap.parse_args()
    OUT.mkdir(exist_ok=True)
    if not a.no_inputs:
        make_inputs()
    engine = lattice.Lattice()
    engine.run(np.full((32, 32), 128, dtype=np.float32))
    table = {}
    for path in sorted(DEV.glob("*.png")):
        name = path.stem
        if a.only and a.only not in name:
            continue
        lum = np.asarray(Image.open(path).convert("L"), dtype=np.float64)
        results, times = {}, {}
        for m in ("atkinson", "dbs"):
            results[m], times[m] = baseline(m, lum)
        lattice.sync(engine.dev)
        t0 = time.perf_counter()
        stats = {}
        results["lattice"] = engine.run(lum.astype(np.float32), stats)
        lattice.sync(engine.dev)
        times["lattice"] = 1000 * (time.perf_counter() - t0)
        table[name] = {}
        for m, dots in results.items():
            row = measure(lum, dots)
            if name == "flats":
                row.update(texture(dots))
            row["ms"] = times[m]
            table[name][m] = row
        table[name]["lattice"].update({f"opt_{k}": v for k, v in stats.items()})
        r = table[name]
        print(
            f"{name:14s} {lum.shape[1]}x{lum.shape[0]}  lattice {times['lattice']:.0f} ms  "
            + "  ".join(
                f"{k}: " + "/".join(f"{r[m][k]:.3f}" for m in ("atkinson", "dbs", "lattice"))
                for k in ("hvs1.5_ideal", "hvs1.5_gain60", "tone_gain60", "ssim_gain60", "edge_corr_gain60")
            )
        )
        if not a.no_sheets:
            sheet(name, lum, results)
    (OUT / "metrics.json").write_text(json.dumps(table, indent=1))


if __name__ == "__main__":
    main()
