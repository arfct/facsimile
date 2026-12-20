"""Independent evaluation of 1-bit dithers for Facsimile's thermal printers.

    tools/dither-eval/run.sh [--new CMD_OR_DIR] [--method NAME=CMD_OR_DIR ...]

CMD_OR_DIR is either
  - a directory holding <W>/<name>.png outputs (W = 384, 576) for every corpus
    image (0 = black dot, 255 = white), or
  - a command; it is run once per width as `CMD --batch IN_DIR OUT_DIR`
    (or with {in} / {out} substituted if the command contains them).

Baselines are the production methods in server/public/render/dither.js, run
in Node. See README.md for every metric, the printer model and the
pre-registered verdict rule.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import shlex
import subprocess
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import metrics as M  # noqa: E402
import face_eval as FE  # noqa: E402
import extremes as X  # noqa: E402

REPO = HERE.parent.parent
CORPUS = HERE / "corpus"
OUT = HERE / "out"
EXT_SET = "extremes"  # corpus/extremes, made by make_extremes.py
EXT_PREFIXES = ("dead/", "hl/", "sh/")  # secondary extreme-tone metrics on photos (not in the primary family)
BASELINES = ["atkinson", "dbs", "floyd-steinberg", "bayer", "halftone"]
REFERENCES = ["atkinson", "dbs", "floyd-steinberg"]


# ------------------------------------------------------------------ methods
def corpus_names(w: int) -> list[str]:
    return sorted(p.stem for p in (CORPUS / str(w)).glob("*.png"))


def run_baselines(widths, force: bool) -> dict:
    timings = {}
    procs = []
    for w in widths:
        raw = OUT / "raw" / str(w)
        raw.mkdir(parents=True, exist_ok=True)
        for name in corpus_names(w):
            a = np.asarray(Image.open(CORPUS / str(w) / f"{name}.png").convert("L"))
            (raw / f"{name}.gray").write_bytes(a.tobytes())
            (raw / f"{name}.json").write_text(json.dumps({"w": a.shape[1], "h": a.shape[0]}))
        for m in BASELINES:
            dest = OUT / "methods" / m / str(w)
            if not force and dest.exists() and len(list(dest.glob("*.png"))) == len(corpus_names(w)):
                continue
            tmp = OUT / "rawout" / m / str(w)
            procs.append((m, w, tmp, subprocess.Popen(["node", str(HERE / "baselines.mjs"), m, str(raw), str(tmp)])))
    for m, w, tmp, p in procs:
        if p.wait() != 0:
            raise SystemExit(f"baseline {m} @ {w} failed")
        dest = OUT / "methods" / m / str(w)
        dest.mkdir(parents=True, exist_ok=True)
        for name in corpus_names(w):
            meta = json.loads((OUT / "raw" / str(w) / f"{name}.json").read_text())
            a = np.frombuffer((tmp / f"{name}.gray").read_bytes(), np.uint8).reshape(meta["h"], meta["w"])
            Image.fromarray(a).save(dest / f"{name}.png")
        (dest / "timings.json").write_text((tmp / "timings.json").read_text())
    for m in BASELINES:
        for w in widths:
            tj = OUT / "methods" / m / str(w) / "timings.json"
            if tj.exists():
                t = json.loads(tj.read_text())
                timings.setdefault(m, {})[str(w)] = {"total_ms": sum(t.values()), "per_image_ms": t}
    return timings


def split_inputs(sets, split: str | None, keep_photos: set, keep_faces: set) -> dict:
    """Input dir per set. Under a split the method only sees that split's photos
    and faces (plus the shared synthetic tests): copies in out/split/<split>/<set>."""
    if not split:
        return {s: CORPUS / str(s) for s in sets}
    photo_like = set(json.loads((CORPUS / "meta.json").read_text())["photos"])
    dirs = {}
    for s in sets:
        src, dst = CORPUS / str(s), OUT / "split" / split / str(s)
        dst.mkdir(parents=True, exist_ok=True)
        for old in dst.glob("*.png"):
            old.unlink()
        for f in src.glob("*.png"):
            n = f.stem
            if s == FE.SET:
                ok = n.rsplit("-", 2)[0] in keep_faces
            else:
                ok = n not in photo_like or n in keep_photos
            if ok:
                os.link(f, dst / f.name)
        dirs[s] = dst
    return dirs


def run_external(name: str, spec: str, widths, inputs: dict | None = None) -> dict:
    inputs = inputs or {w: CORPUS / str(w) for w in widths}
    dest_root = OUT / "methods" / name
    p = Path(spec).expanduser()
    timings = {}
    if p.is_dir():
        for w in widths:
            src = p / str(w)
            if not src.is_dir():
                raise SystemExit(f"{name}: {src} missing (expected <DIR>/<width>/<name>.png)")
            dest = dest_root / str(w)
            dest.mkdir(parents=True, exist_ok=True)
            for n in sorted(q.stem for q in inputs[w].glob("*.png")):
                f = src / f"{n}.png"
                if not f.exists():
                    raise SystemExit(f"{name}: missing output {f}")
                Image.open(f).save(dest / f"{n}.png")
        return {}
    for w in widths:
        dest = dest_root / str(w)
        dest.mkdir(parents=True, exist_ok=True)
        for old in dest.glob("*.png"):
            old.unlink()
        inn = str(inputs[w])
        if "{in}" in spec or "{out}" in spec:
            cmd = spec.replace("{in}", shlex.quote(inn)).replace("{out}", shlex.quote(str(dest)))
        else:
            cmd = f"{spec} --batch {shlex.quote(inn)} {shlex.quote(str(dest))}"
        print(f"[{name} @ {w}] {cmd}", file=sys.stderr)
        t0 = time.perf_counter()
        r = subprocess.run(cmd, shell=True, cwd=REPO)
        dt = (time.perf_counter() - t0) * 1000
        if r.returncode != 0:
            raise SystemExit(f"{name}: command failed ({r.returncode})")
        timings[str(w)] = {"total_ms": dt, "note": "wall clock incl. process start-up"}
    return timings


def load_dots(method: str, w: int | str, name: str) -> tuple[np.ndarray, dict]:
    """Returns b (1 = black) and validation notes."""
    a = np.asarray(Image.open(OUT / "methods" / method / str(w) / f"{name}.png").convert("L"))
    notes = {}
    nonbin = int(((a != 0) & (a != 255)).sum())
    if nonbin:
        notes["non_binary_pixels"] = nonbin
    return (a < 128).astype(np.uint8), notes


# ------------------------------------------------------------------ scoring
def score_one(args):
    method, w, name, kind, extra = args
    lum = np.asarray(Image.open(CORPUS / str(w) / f"{name}.png").convert("L"))
    b, notes = load_dots(method, w, name)
    if b.shape != lum.shape:
        return method, w, name, {"error": f"shape {b.shape} != {lum.shape}"}
    if kind == "photo":
        r = M.photo_metrics(lum, b)
        r.update(X.extreme_photo_metrics(lum, b))
    elif kind == "ramp":
        r = M.ramp_metrics(lum, b)
    elif kind == "wedge":
        r = M.wedge_metrics(lum, b, extra["layout"], extra["patch"])
    elif kind == "text":
        r = M.photo_metrics(lum, b)
    else:
        r = M.flat_metrics(lum, b)
    r.update(notes)
    return method, w, name, r


def score_ext(args):
    method, name, info = args
    lum = np.asarray(Image.open(CORPUS / EXT_SET / f"{name}.png").convert("L"))
    b, notes = load_dots(method, EXT_SET, name)
    if b.shape != lum.shape:
        return method, name, {"error": f"shape {b.shape} != {lum.shape}"}
    r = X.texture_metrics(lum, b) if info["kind"] == "texture" else X.ramp_levels(lum, b, info["side"])
    r.update(notes)
    return method, name, r


def kind_of(name: str) -> str:
    if name.startswith("flat-"):
        return "flat"
    if name in ("ramp", "wedge", "text"):
        return name
    return "photo"


# ------------------------------------------------------------------ stats
def wilcoxon_p(d: np.ndarray) -> float:
    from scipy.stats import wilcoxon

    d = d[np.isfinite(d)]
    if len(d) == 0 or np.all(d == 0):
        return 1.0
    return float(wilcoxon(d, zero_method="wilcox", alternative="two-sided").pvalue)


def boot_ci(d: np.ndarray, n=10000, seed=0):
    rng = np.random.default_rng(seed)
    idx = rng.integers(0, len(d), (n, len(d)))
    meds = np.median(d[idx], axis=1)
    return float(np.quantile(meds, 0.025)), float(np.quantile(meds, 0.975))


def holm(ps: list[float]) -> list[float]:
    order = np.argsort(ps)
    m = len(ps)
    adj = [0.0] * m
    run = 0.0
    for rank, i in enumerate(order):
        run = max(run, min(1.0, (m - rank) * ps[i]))
        adj[i] = run
    return adj


def compare(per_image: dict, a: str, b: str, metrics: list[str], primary: list[str] | None = None) -> dict:
    """a vs b on photos (or faces); diff = a - b; 'better' means a is better than b."""
    names = sorted(set(per_image[a]) & set(per_image[b]))
    rows = {}
    for m in metrics:
        va = np.array([per_image[a][n][m] for n in names])
        vb = np.array([per_image[b][n][m] for n in names])
        d = va - vb
        s = M.direction(m)
        wins = int((s * d > 0).sum())
        rows[m] = {
            "n": len(names),
            "mean_a": float(va.mean()),
            "mean_b": float(vb.mean()),
            "median_diff": float(np.median(d)),
            "ci95": boot_ci(d),
            "wins": wins,
            "losses": int((s * d < 0).sum()),
            "p": wilcoxon_p(d),
        }
    adj = holm([rows[m]["p"] for m in metrics])
    for m, p in zip(metrics, adj):
        r = rows[m]
        r["p_holm"] = p
        s = M.direction(m)
        lo, hi = r["ci95"]
        sig = p < 0.05 and (lo > 0 or hi < 0)
        r["verdict"] = "better" if sig and s * r["median_diff"] > 0 else "worse" if sig and s * r["median_diff"] < 0 else "n.s."
    if primary is None:
        primary = [m for m in metrics if m.startswith(("rmse/nasanen", "rmse/mannos")) and not m.endswith("gain-strong")] + ["ms_ssim"]
    stress = [m for m in metrics if m.endswith("gain-strong")]
    better_all_primary = all(rows[m]["verdict"] == "better" for m in primary)
    worse_any = [m for m in metrics if rows[m]["verdict"] == "worse"]
    worse_core = [m for m in worse_any if m not in stress]
    if better_all_primary and not worse_any:
        verdict = "BETTER (robust to strong dot gain)"
    elif better_all_primary and not worse_core:
        verdict = "BETTER (but worse under strong dot gain)"
    else:
        verdict = "NOT PROVEN"
    return {
        "a": a,
        "b": b,
        "metrics": rows,
        "primary": primary,
        "stress": stress,
        "verdict": verdict,
        "better_count": sum(rows[m]["verdict"] == "better" for m in metrics),
        "worse": worse_any,
    }


# ------------------------------------------------------------------ report
def fmt(v, m=""):
    if isinstance(v, float):
        if math.isnan(v):
            return "nan"
        if "p" == m:
            return f"{v:.2g}"
        return f"{v:.4f}"
    return str(v)


def table(methods, cols, val):
    lines = ["| method | " + " | ".join(cols) + " |", "|---" * (len(cols) + 1) + "|"]
    for me in methods:
        lines.append(f"| {me} | " + " | ".join(fmt(val(me, c)) for c in cols) + " |")
    return "\n".join(lines)


def short(m):
    return m.replace("rmse/", "").replace("/ideal", "").replace("gain-", "")


def write_report(res: dict, path: Path):
    methods = res["methods"]
    pm = res["photo_metrics"]
    L = ["# Dither evaluation", ""]
    L.append(
        f"Generated by `tools/dither-eval/run.sh`. Split: **{res['split']['name']}** (splits.json). Corpus: {res['n_photos']} held-out photos "
        f"(Kodak 24 + astronaut, or the split's half) at widths {res['widths']}; per-image values are averaged over the "
        "two widths before the paired tests (n = photos). Darkness units (0 white, 1 black). "
        "Methods, models and the verdict rule: README.md. Runtime of this run: "
        f"{res['runtime_s']:.0f} s."
    )
    if res.get("faces"):
        L += ["", "Face verdicts (low-resolution face set, see \"Low-resolution faces\"): " + "; ".join(
            f"{c['a']} vs {c['b']} @ {N} dots: **{c['verdict']}**" for N, ps in res["faces"]["per_size"].items() for c in ps["comparisons"]) + "."]
    if res.get("extremes"):
        L += ["", "Extreme tones and dead swaths (secondary, outside the pre-registered rule): " + "; ".join(
            f"{c['a']} vs {c['b']}: **{c['verdict']}**" for c in res["extremes"]["comparisons"]) + "."]
    L += ["", "## Photos: HVS-filtered RMSE (lower is better)", ""]
    for g in M.GAIN_MODELS:
        cols = [f"rmse/{e}/{g}" for e in M.EYE_MODELS]
        L += [f"### printer: {g}", "", table(methods, [short(c).replace('/' + g.replace('gain-', ''), '') for c in cols], lambda me, c, g=g: res["means"][me][f"rmse/{c}/{g}"]), ""]
    L += ["Printer models (circular dot overlap, Pappas & Neuhoff): " + "; ".join(
        f"{g}: r = {v['radius_pitch']} pitch ({v['radius_mm']:.3f} mm), alpha = {v['alpha']:.2f}, lone dot area {v['isolated_dot_area']:.2f} cells, "
        f"solid black covers {v['solid_black_coverage']:.3f}, a lone white hole stays {1 - v['lone_white_hole_coverage']:.2f} white"
        for g, v in res["gain_models"].items()), ""]
    L += ["## Photos: structure and edges (higher is better)", ""]
    cols = ["ssim", "ms_ssim", "grad_mag_corr", "grad_cos", "edge_f1"]
    L += [table(methods, cols, lambda me, c: res["means"][me][c]), ""]
    L += ["## Per-width means (Näsänen RMSE, ideal / mild / strong)", ""]
    cols = [f"{w}:{g}" for w in res["widths"] for g in M.GAIN_MODELS]
    L += [table(methods, cols, lambda me, c: res["means_by_width"][me][c.split(":")[0]][f"rmse/nasanen/{c.split(':')[1]}"]), ""]
    L += ["## Text / line-art page (mean of widths)", ""]
    cols = ["rmse/nasanen/ideal", "rmse/nasanen/gain-strong", "ms_ssim", "edge_f1"]
    L += [table(methods, cols, lambda me, c: res["synthetic"][me]["text"][c]), ""]
    L += ["## Tone: ramp and step wedge (mean of widths)", ""]
    cols = ["ramp_mae/ideal", "ramp_mae/gain-mild", "ramp_mae/gain-strong", "wedge_tone_mae/ideal", "wedge_tone_mae/gain-mild",
            "highlight_retention", "shadow_retention", "shadow_retention/gain-strong", "violations_pure"]
    L += [table(methods, cols, lambda me, c: res["synthetic"][me]["tone"][c]), ""]
    L += ["## Texture on flat greys (mean over 11 levels and widths; lower is better)", ""]
    cols = ["lowfreq_frac", "aniso_db", "flat_noise/nasanen", "flat_noise/g1.5", "flat_tone_err/ideal", "flat_tone_err/gain-mild"]
    L += [table(methods, cols, lambda me, c: res["synthetic"][me]["flat"][c]), ""]
    L += ["Per-level texture values are in results.json (`synthetic_detail`).", ""]
    L += ["## Paired comparisons on photos", ""]
    L.append("diff = A − B per photo; `wins` counts photos where A is better. p: two-sided Wilcoxon signed-rank; "
             "p_holm: Holm-adjusted across the metrics of one comparison; CI: bootstrap 95% of the median difference. "
             "`better`/`worse` needs p_holm < 0.05 and a CI excluding 0. Verdict BETTER needs `better` on every "
             "primary metric (Näsänen and Mannos RMSE under the ideal and mild printers, and MS-SSIM) and `worse` on no "
             "metric outside the strong-gain stress set; it is qualified by whether it is also not worse under strong gain.")
    L.append("")
    for c in res["comparisons"]:
        L += [f"### {c['a']} vs {c['b']}: **{c['verdict']}** ({c['better_count']}/{len(c['metrics'])} metrics better; worse on: {', '.join(c['worse']) or 'none'})", ""]
        L.append("| metric | mean A | mean B | median diff | 95% CI | wins/losses | p | p_holm | |")
        L.append("|---|---|---|---|---|---|---|---|---|")
        for m, r in c["metrics"].items():
            L.append(f"| {m} | {r['mean_a']:.4f} | {r['mean_b']:.4f} | {r['median_diff']:+.4f} | [{r['ci95'][0]:+.4f}, {r['ci95'][1]:+.4f}] | {r['wins']}/{r['losses']} | {r['p']:.2g} | {r['p_holm']:.2g} | {r['verdict']} |")
        L.append("")
    if res.get("extremes"):
        L += ext_report_lines(res["extremes"], methods)
    if res.get("faces"):
        L += FE.report_lines(res["faces"], methods)
    L += ["## Sanity check (repo plan: DBS 0.019, FS 0.024, Atkinson 0.064, Gaussian σ 1.2, waterfall photo at 368)", ""]
    L += [res["sanity"]["text"], ""]
    L += ["## Runtimes (ms, total per width)", ""]
    for me, t in res["timings"].items():
        L.append(f"- {me}: " + ", ".join(f"{w}: {v['total_ms']:.0f}" for w, v in t.items()))
    L.append("")
    if res.get("validation"):
        L += ["## Validation notes", "", "```", json.dumps(res["validation"], indent=1), "```", ""]
    path.write_text("\n".join(L))


def ext_report_lines(ext: dict, methods) -> list[str]:
    L = ["## Extreme tones and dead swaths (secondary)", ""]
    L.append("Added after the primary rule was fixed, at Nicholas's request (avoid large pure white/black areas where the image has "
             "detail; keep variation at the extremes instead of clipping it). **These metrics are not part of the pre-registered "
             "verdict, which is unchanged** (the photo family above still has the same 20 metrics and Holm correction). Definitions: "
             "README.md \"Extreme tones and dead swaths\" and `extremes.py`. Mild dot-gain printer unless stated; photos averaged over "
             "the two widths.")
    L.append("")
    pm = ext["photo_means"]
    cols = ["dead/area", "dead/detail/area", "dead/white/area", "dead/black/area", "dead/largest", "hl/corr/gain-mild", "sh/corr/gain-mild",
            "hl/rmse/nasanen/gain-mild", "sh/rmse/nasanen/gain-mild"]
    L += ["### Photos (mean over photos; dead/largest in dots, 1 dot = 0.0157 mm²; hl/sh means over photos where defined)", "",
          table(methods, cols, lambda me, c: pm[me][c]), ""]
    if "ramps" in ext:
        L += ["### Synthetic extreme textures (mean of 9 tests per side)", ""]
        cols = ["ext/corr/ideal", "ext/corr/gain-mild", "ext/rmse/nasanen/gain-mild", "ext/ink"]
        for side in ("hl", "sh"):
            L += [f"{'Highlights (base 2/4/6 %)' if side == 'hl' else 'Shadows (base 94/96/98 %)'}, amplitude 1/2/3 %, sine and noise:", "",
                  table(methods, cols, lambda me, c, side=side: ext[f"synthetic_{side}_means"][me][c]), ""]
        mp = ext["meta"]["images"]
        tex = [n for n, i in mp.items() if i["kind"] == "texture"]
        L += ["Per test, ext/corr/gain-mild:", "", "| test | " + " | ".join(methods) + " |", "|---" * (len(methods) + 1) + "|"]
        for n in sorted(tex):
            L.append(f"| {n} | " + " | ".join(fmt(ext["synthetic_per_image"][me][n]["ext/corr/gain-mild"]) for me in methods) + " |")
        L.append("")
        b = ext["ramps"][methods[0]]["hl"]["bins"]
        L += [f"### End ramps (0–10 % and 90–100 % darkness, {b} 8-bit levels each)", "",
              "levels = monotonic distinct printed levels (new running maximum by > 0.25 code); onset = hl: darkness of the first "
              "level with any ink, sh: darkness where the print first reaches solid black.", ""]
        cols = [f"{s}:{k}/{g}" for s in ("hl", "sh") for k, g in (("levels", "ideal"), ("levels", "gain-mild"), ("levels", "gain-strong"), ("onset", "gain-mild"), ("tone_mae", "gain-mild"))]
        L += [table(methods, cols, lambda me, c: ext["ramps"][me][c.split(":")[0]][c.split(":")[1]]), ""]
    L.append("### Paired comparisons (extremes)")
    L.append("")
    L.append("Same tests as the photos (Wilcoxon, bootstrap CI of the median difference, wins/losses); each group uses the images "
             "where its metrics are defined (n per group shown); Holm across all metrics of this section for one comparison. "
             "Summary label: BETTER at the extremes = `better` on dead/area and on every mild-gain correlation (photo highlights, "
             "photo shadows, synthetic hl, synthetic sh) and `worse` on none; WORSE lists any `worse` metric; else NOT PROVEN.")
    L.append("")
    for c in ext["comparisons"]:
        L += [f"**{c['a']} vs {c['b']}: {c['verdict']}** (n: " + ", ".join(f"{g} {n}" for g, n in c["n"].items()) + ")", ""]
        L.append("| group:metric | mean A | mean B | median diff | 95% CI | wins/losses | p | p_holm | |")
        L.append("|---|---|---|---|---|---|---|---|---|")
        for m, r in c["metrics"].items():
            L.append(f"| {m} | {r['mean_a']:.4f} | {r['mean_b']:.4f} | {r['median_diff']:+.4f} | [{r['ci95'][0]:+.4f}, {r['ci95'][1]:+.4f}] | "
                     f"{r['wins']}/{r['losses']} | {r['p']:.2g} | {r['p_holm']:.2g} | {r['verdict']} |")
        L.append("")
    return L


# ------------------------------------------------------------------ contact sheet
CROPS = [  # (image, width, y, x, h, w)
    ("kodim04", 384, 170, 70, 110, 150),  # face
    ("kodim04", 576, 255, 105, 165, 225),  # same face, 576 wide
    ("astronaut", 384, 10, 100, 110, 150),  # face
    ("kodim23", 384, 50, 30, 110, 150),  # parrot, smooth background
    ("kodim08", 384, 20, 180, 110, 150),  # fine architecture detail
    ("text", 384, 110, 0, 110, 200),  # small type, hairlines
    ("text", 384, 300, 100, 110, 180),  # zone plate
    ("ramp", 384, 0, 0, 40, 192),  # dark half of the ramp
    ("ramp", 384, 0, 192, 40, 192),  # light half
    ("wedge", 384, 0, 0, 96, 192),  # highlights 254..247
    ("wedge", 384, 192, 0, 96, 192),  # shadows 1..8
    ("flat-191", 384, 64, 64, 96, 128),  # 25% grey texture
    ("flat-064", 384, 64, 64, 96, 128),  # 75% grey texture
    ("ext-ramp-hl", "extremes", 0, 0, 64, 192),  # 0..5 % darkness
    ("ext-ramp-sh", "extremes", 0, 192, 64, 192),  # 95..100 %
    ("ext-hl-sine-b04-a2", "extremes", 32, 32, 96, 128),  # 4 % +- 2 % bars
    ("ext-sh-sine-b96-a2", "extremes", 32, 32, 96, 128),  # 96 % +- 2 % bars
]
DEAD_SHEET = ("kodim15", 384)  # dead-swath overlay


def printed_preview(b: np.ndarray, r: float, scale=3, ss=4) -> np.ndarray:
    """Dots as discs of radius r pitches, rendered at scale with ss-x supersampling."""
    S = scale * ss
    big = np.kron(b, np.ones((S, S), np.uint8)).astype(bool)
    rr = r * S
    k = int(math.ceil(rr))
    yy, xx = np.mgrid[-k : k + 1, -k : k + 1]
    disc = (yy**2 + xx**2) <= rr * rr
    centres = np.zeros_like(big)
    centres[S // 2 :: S, S // 2 :: S] = b.astype(bool)
    ink = ndi_binary_dilation(centres, disc)
    h, w = b.shape
    cov = ink.reshape(h * scale, ss, w * scale, ss).mean((1, 3))
    return (255 * (1 - cov)).astype(np.uint8)


def ndi_binary_dilation(a, s):
    from scipy import ndimage as ndi

    return ndi.binary_dilation(a, structure=s)


def contact_sheets(methods, dest: Path, fr: dict | None = None, keep: set | None = None):
    from PIL import ImageDraw, ImageFont

    dest.mkdir(parents=True, exist_ok=True)
    for old in dest.glob("*.png"):
        old.unlink()
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Menlo.ttc", 16)
    except OSError:
        font = ImageFont.load_default()
    files = []
    face_files = FE.contact_sheets(methods, dest, fr) if fr else []
    for name, w, y, x, h, cw in CROPS:
        if not all((OUT / "methods" / me / str(w) / f"{name}.png").exists() for me in methods) or (keep is not None and name not in keep and not str(w) == EXT_SET):
            continue
        lum = np.asarray(Image.open(CORPUS / str(w) / f"{name}.png").convert("L"))
        sl = (slice(y, y + h), slice(x, x + cw))
        rows = []
        for printed in (False, True):
            tiles = [("original", np.kron(lum[sl], np.ones((3, 3), np.uint8)))]
            for me in methods:
                b, _ = load_dots(me, w, name)
                bb = b[sl]
                tiles.append((me, printed_preview(bb, M.GAIN_MODELS["gain-strong"]) if printed else np.kron((1 - bb) * 255, np.ones((3, 3), np.uint8)).astype(np.uint8)))
            rows.append(tiles)
        th, tw = rows[0][0][1].shape
        pad, lab = 12, 24
        ncols = len(rows[0])
        sheet = Image.new("L", (ncols * (tw + pad) + pad, 2 * (th + lab + pad) + pad + 22), 200)
        d = ImageDraw.Draw(sheet)
        d.text((pad, 4), f"{name} @ {w} dots, crop y{y} x{x}, 3x nearest. Top: dots. Bottom: simulated print, strong dot gain (r={M.GAIN_MODELS['gain-strong']} pitch).", fill=0, font=font)
        for r, tiles in enumerate(rows):
            for c, (label, img) in enumerate(tiles):
                X = pad + c * (tw + pad)
                Y = 22 + pad + r * (th + lab + pad)
                d.text((X, Y), label, fill=0, font=font)
                sheet.paste(Image.fromarray(img), (X, Y + lab))
        fn = f"{name}-{w}-y{y}x{x}.png"
        sheet.save(dest / fn)
        files.append(fn)
    if keep is None or DEAD_SHEET[0] in keep:
        files.append(dead_sheet(methods, dest, font))
    html = ["<!doctype html><meta charset=utf-8><title>dither-eval contact sheets</title>",
            "<style>body{font:14px system-ui;background:#ccc;margin:16px}img{image-rendering:pixelated;max-width:none;display:block;margin:8px 0 24px}</style>",
            "<h1>Dither evaluation: contact sheets</h1><p>Each sheet: original luminance, then each method. 3x nearest-neighbour. "
            "Bottom row simulates the strong dot-gain printer model. Scroll sideways on narrow screens. "
            "<a href='report.html'>Report</a></p>"]
    if face_files:
        html.append("<h2>Low-resolution faces</h2><p>Face 24, 40 and 64 dots wide (cheek to cheek), close crop and placed in a 384-wide frame "
                    "(the frame sheets show the detector window). Each row: original, every method's dots (with the legibility score of its "
                    "eye-filtered mild-gain print), then every method under strong dot gain. 3x nearest-neighbour.</p>")
        for fn in face_files:
            html.append(f"<h3>{fn}</h3><img src='{fn}' alt='{fn}'>")
        html.append("<h2>Photos and synthetic tests</h2><p>Includes the extreme-tone tests (ext-*: 0–5 % and 95–100 % ramp halves, 4 % and 96 % bases with ±2 % bars) and a dead-swath overlay.</p>")
    for fn in files:
        html.append(f"<h3>{fn}</h3><img src='{fn}' alt='{fn}'>")
    (dest / "index.html").write_text("\n".join(html))
    return files


def dead_sheet(methods, dest: Path, font) -> str:
    """Mild-gain print of one photo per method, dead swaths tinted red."""
    from PIL import ImageDraw

    name, w = DEAD_SHEET
    lum = np.asarray(Image.open(CORPUS / str(w) / f"{name}.png").convert("L"))
    tiles = [("original", np.repeat(lum[..., None], 3, 2))]
    for me in methods:
        b, _ = load_dots(me, w, name)
        r, dead = X.dead_swaths(lum, b)
        g = (255 * (1 - M.print_model(b, "gain-mild"))).astype(np.uint8)
        rgb = np.repeat(g[..., None], 3, 2).astype(np.float64)
        rgb[dead] = rgb[dead] * 0.5 + np.array([255, 0, 0]) * 0.5
        tiles.append((f"{me}: {100 * r['dead/area']:.1f}%, max {r['dead/largest']:.0f}", rgb.astype(np.uint8)))
    th, tw = lum.shape
    pad, lab, ncol = 24, 24, 3
    nrow = (len(tiles) + ncol - 1) // ncol
    sheet = Image.new("RGB", (pad + ncol * (tw + pad), 50 + nrow * (th + lab + pad)), (200, 200, 200))
    d = ImageDraw.Draw(sheet)
    d.text((pad, 6), f"{name} @ {w}: mild dot-gain print, 1x. Red = dead swath: solid white/black 8x8 windows where the original\nhas detail or asks for >= 2 dots. Label: dead share of area, largest connected swath in dots.", fill=0, font=font)
    for i, (label, img) in enumerate(tiles):
        X0, Y0 = pad + (i % ncol) * (tw + pad), 50 + (i // ncol) * (th + lab + pad)
        d.text((X0, Y0), label, fill=0, font=font)
        sheet.paste(Image.fromarray(img), (X0, Y0 + lab))
    fn = f"dead-swaths-{name}-{w}.png"
    sheet.save(dest / fn)
    return fn


# ------------------------------------------------------------------ sanity
def sanity(methods_available) -> dict:
    """Reproduce the plan's comparison: Gaussian sigma 1.2 eye, ideal printer,
    368 dots wide, for the three methods, on every Kodak photo."""
    import tempfile

    out = {}
    names = [f"kodim{k:02d}" for k in range(1, 25)] + ["astronaut"]
    src = OUT / "sanity368"
    raw = src / "raw"
    raw.mkdir(parents=True, exist_ok=True)
    import fetch_corpus as F

    photos = {p.stem: Image.open(p) for p in (CORPUS / "raw").glob("kodim*.png")}
    from skimage import data

    photos["astronaut"] = Image.fromarray(data.astronaut())
    lums = {}
    for n in names:
        a = F.lum_of(photos[n], 368)
        lums[n] = a
        (raw / f"{n}.gray").write_bytes(a.tobytes())
        (raw / f"{n}.json").write_text(json.dumps({"w": a.shape[1], "h": a.shape[0]}))
    for m in ("dbs", "floyd-steinberg", "atkinson"):
        subprocess.run(["node", str(HERE / "baselines.mjs"), m, str(raw), str(src / m)], check=True)
        vals = []
        for n in names:
            a = lums[n]
            b = (np.frombuffer((src / m / f"{n}.gray").read_bytes(), np.uint8).reshape(a.shape) == 0).astype(float)
            t = 1 - a / 255.0
            vals.append(float(np.sqrt(np.mean((M.eye(b, "g1.2") - M.eye(t, "g1.2")) ** 2))))
        out[m] = {"per_image": dict(zip(names, vals)), "mean": float(np.mean(vals)), "median": float(np.median(vals))}
    d, f, a = (out[m]["mean"] for m in ("dbs", "floyd-steinberg", "atkinson"))
    order_ok = sum(out["dbs"]["per_image"][n] < out["floyd-steinberg"]["per_image"][n] < out["atkinson"]["per_image"][n] for n in names)
    out["text"] = (
        f"Gaussian σ 1.2 RMSE at 368 dots, ideal printer, mean over {len(names)} photos: DBS {d:.4f}, FS {f:.4f}, "
        f"Atkinson {a:.4f}. Ordering DBS < FS < Atkinson holds on {order_ok}/{len(names)} photos. "
        f"Closest photo to the plan's figures: see results.json `sanity`."
    )
    return out


# ------------------------------------------------------------------ main
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--new", help="the candidate method: command or output directory (named 'new')")
    ap.add_argument("--method", action="append", default=[], help="extra NAME=CMD_OR_DIR")
    ap.add_argument("--widths", default="384,576")
    ap.add_argument("--force-baselines", action="store_true")
    ap.add_argument("--jobs", type=int, default=min(16, os.cpu_count() or 4))
    ap.add_argument("--no-sanity", action="store_true")
    ap.add_argument("--no-faces", action="store_true", help="skip the low-resolution face tests")
    ap.add_argument("--split", choices=["dev", "test"], help="score only that half of the photos and faces (splits.json); "
                    "the method only receives that half. Default: everything")
    ap.add_argument("--quick", action="store_true", help="no contact sheets, no sanity check; print verdicts and a compact table")
    args = ap.parse_args()
    # Runs share out/methods/<name> and out/split/: serialise concurrent runs (e.g. a tuning loop plus a full run).
    import fcntl

    OUT.mkdir(parents=True, exist_ok=True)
    lock = open(OUT / ".lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("another dither-eval run is in progress; waiting for it to finish", file=sys.stderr, flush=True)
        fcntl.flock(lock, fcntl.LOCK_EX)
    if args.quick:
        args.no_sanity = True
    splits = json.loads((HERE / "splits.json").read_text())
    suffix = f"-{args.split}" if args.split else ""
    t0 = time.perf_counter()
    widths = [int(w) for w in args.widths.split(",")]
    meta = json.loads((CORPUS / "meta.json").read_text())

    faces = not args.no_faces and (FE.FACES / "meta.json").exists()
    ext_meta = json.loads((CORPUS / EXT_SET / "meta.json").read_text()) if (CORPUS / EXT_SET / "meta.json").exists() else None
    sets = widths + ([FE.SET] if faces else []) + ([EXT_SET] if ext_meta else [])
    timings = run_baselines(sets, args.force_baselines)
    keep_photos = set(splits["photos"][args.split]) if args.split else set(meta["photos"])
    keep_faces = set(splits["faces"][args.split]) if args.split else None
    inputs = split_inputs(sets, args.split, keep_photos, keep_faces or set())
    extra = [("new", args.new)] if args.new else []
    for s in args.method:
        n, _, spec = s.partition("=")
        extra.append((n, spec))
    for n, spec in extra:
        timings[n] = run_external(n, spec, sets, inputs)
    methods = BASELINES + [n for n, _ in extra]

    jobs = []
    for me in methods:
        for w in widths:
            for name in corpus_names(w):
                if name in meta["photos"] and name not in keep_photos:
                    continue
                k = kind_of(name)
                ex = {"layout": meta["synthetic"]["wedge_layout"][str(w)], "patch": meta["synthetic"]["patch"]} if k == "wedge" else None
                jobs.append((me, w, name, k, ex))
    if "new" in methods:
        pairs = [("new", r) for r in REFERENCES]
    else:
        pairs = [("dbs", "atkinson"), ("floyd-steinberg", "atkinson"), ("dbs", "floyd-steinberg")]
    pairs += [(n, r) for n, _ in extra if n != "new" for r in REFERENCES]
    raw = {}
    fr = None
    with ProcessPoolExecutor(args.jobs) as pool:
        for me, w, name, r in pool.map(score_one, jobs, chunksize=4):
            raw.setdefault(me, {}).setdefault(str(w), {})[name] = r
        ext_raw = {}
        if ext_meta:
            ej = [(me, n, i) for me in methods for n, i in ext_meta["images"].items()]
            for me, n, r in pool.map(score_ext, ej, chunksize=4):
                if "error" in r:
                    raise SystemExit(f"invalid extremes output {me} {n}: {r['error']}")
                ext_raw.setdefault(me, {})[n] = r
        if faces:
            tf = time.perf_counter()
            fr = FE.evaluate(methods, pool, pairs, compare, keep_faces)
            fr["scoring_s"] = time.perf_counter() - tf
    validation = {}
    for me in methods:
        for w in raw[me]:
            for name, r in raw[me][w].items():
                if "error" in r or "non_binary_pixels" in r:
                    validation.setdefault(me, {}).setdefault(w, {})[name] = {k: r[k] for k in ("error", "non_binary_pixels") if k in r}
    errors = [(me, w, n) for me in validation for w in validation[me] for n in validation[me][w] if "error" in validation[me][w][n]]
    if errors:
        raise SystemExit(f"invalid outputs: {errors[:5]}")

    photos = [n for n in meta["photos"] if n in keep_photos]
    photo_metrics = list(raw[methods[0]][str(widths[0])][photos[0]].keys())
    photo_metrics = [m for m in photo_metrics if m != "non_binary_pixels" and not m.startswith(EXT_PREFIXES)]
    ext_photo_metrics = [m for m in raw[methods[0]][str(widths[0])][photos[0]] if m.startswith(EXT_PREFIXES)]
    per_image = {me: {n: {m: float(np.mean([raw[me][str(w)][n][m] for w in widths])) for m in photo_metrics} for n in photos} for me in methods}
    means = {me: {m: float(np.mean([per_image[me][n][m] for n in photos])) for m in photo_metrics} for me in methods}
    means_by_width = {me: {str(w): {m: float(np.mean([raw[me][str(w)][n][m] for n in photos])) for m in photo_metrics} for w in widths} for me in methods}

    synthetic, detail = {}, {}
    for me in methods:
        s = {}
        tone = {}
        for k in raw[me][str(widths[0])]["ramp"]:
            tone[k] = float(np.mean([raw[me][str(w)]["ramp"][k] for w in widths]))
        for k in raw[me][str(widths[0])]["wedge"]:
            tone[k] = float(np.mean([raw[me][str(w)]["wedge"][k] for w in widths]))
        s["tone"] = tone
        s["text"] = {k: float(np.mean([raw[me][str(w)]["text"][k] for w in widths])) for k in raw[me][str(widths[0])]["text"] if k != "non_binary_pixels"}
        flats = [f"flat-{lv:03d}" for lv in meta["synthetic"]["flats"]]
        s["flat"] = {k: float(np.nanmean([raw[me][str(w)][f][k] for w in widths for f in flats])) for k in raw[me][str(widths[0])][flats[0]] if k != "non_binary_pixels"}
        detail[me] = {f: {k: float(np.mean([raw[me][str(w)][f][k] for w in widths])) for k in raw[me][str(widths[0])][f] if k != "non_binary_pixels"} for f in flats}
        synthetic[me] = s

    comparisons = [compare(per_image, a, b, photo_metrics) for a, b in pairs]

    # ---- secondary: extreme tones and dead swaths (own Holm family; primary rule untouched)
    def nmean(v):
        v = [x for x in v if math.isfinite(x)]
        return float(np.mean(v)) if v else float("nan")

    ext_pi = {me: {n: {m: nmean([raw[me][str(w)][n][m] for w in widths]) for m in ext_photo_metrics} for n in photos} for me in methods}
    groups = {
        "photos": (["dead/area", "dead/detail/area", "dead/white/area", "dead/black/area", "dead/largest"], ext_pi),
        "photo highlights": (["hl/corr/ideal", "hl/corr/gain-mild", "hl/rmse/nasanen/gain-mild"], ext_pi),
        "photo shadows": (["sh/corr/ideal", "sh/corr/gain-mild", "sh/rmse/nasanen/gain-mild"], ext_pi),
    }
    ext = {"photo_means": {me: {m: nmean([ext_pi[me][n][m] for n in photos]) for m in ext_photo_metrics} for me in methods},
           "photo_per_image": ext_pi, "photo_per_image_by_width": {me: {str(w): {n: {m: raw[me][str(w)][n][m] for m in ext_photo_metrics} for n in photos} for w in widths} for me in methods}}
    if ext_meta:
        tex = {side: [n for n, i in ext_meta["images"].items() if i["kind"] == "texture" and i["side"] == side] for side in ("hl", "sh")}
        for side, names in tex.items():
            pim = {me: {n: ext_raw[me][n] for n in names} for me in methods}
            groups[f"synthetic {side}"] = (["ext/corr/ideal", "ext/corr/gain-mild", "ext/rmse/nasanen/gain-mild"], pim)
            ext[f"synthetic_{side}_means"] = {me: {m: nmean([ext_raw[me][n][m] for n in names]) for m in ext_raw[me][names[0]] if m != "non_binary_pixels"} for me in methods}
        ext["synthetic_per_image"] = ext_raw
        ext["ramps"] = {me: {side: ext_raw[me][f"ext-ramp-{side}"] for side in ("hl", "sh")} for me in methods}
        ext["meta"] = ext_meta
    ext["groups"] = {g: v[0] for g, v in groups.items()}
    ext["comparisons"] = X.paired(None, pairs, groups, compare, holm)

    san = {"text": "skipped"} if args.no_sanity else sanity(methods)
    res = {
        "widths": widths,
        "methods": methods,
        "n_photos": len(photos),
        "photo_metrics": photo_metrics,
        "means": means,
        "means_by_width": means_by_width,
        "per_image": per_image,
        "per_image_by_width": {me: {w: {n: raw[me][w][n] for n in photos} for w in raw[me]} for me in methods},
        "synthetic": synthetic,
        "synthetic_detail": detail,
        "comparisons": comparisons,
        "gain_models": M.gain_facts(),
        "viewing": {"dpi": M.DPI, "view_mm": M.VIEW_MM, "dots_per_degree": M.DOTS_PER_DEG},
        "sanity": san,
        "timings": timings,
        "validation": validation,
        "faces": fr,
        "extremes": ext,
        "split": {"name": args.split or "all", "photos": photos, "faces": fr["faces"] if fr else [], "rule": splits["rule"]},
    }
    contact = HERE / f"contact{suffix}"
    if not args.quick:
        contact_sheets(methods, contact, fr, None if not args.split else keep_photos | set(n for n in corpus_names(widths[0]) if n not in meta["photos"]))
    res["runtime_s"] = time.perf_counter() - t0
    (HERE / f"results{suffix}.json").write_text(json.dumps(res, indent=1))
    write_report(res, HERE / f"report{suffix}.md")
    if args.quick:
        txt = quick_summary(res, pairs)
        (OUT / f"quick{suffix}.txt").write_text(txt)
        print(txt)
        return
    try:
        import markdown  # noqa: F401
    except ImportError:
        markdown = None
    body = (HERE / "report.md").read_text()
    if markdown:
        html = markdown.markdown(body, extensions=["tables"])
    else:
        import html as H

        html = f"<pre>{H.escape(body)}</pre>"
    (contact / "report.html").write_text(
        "<!doctype html><meta charset=utf-8><title>dither-eval report</title><style>body{font:14px system-ui;margin:16px;max-width:1400px}"
        "table{border-collapse:collapse;font-size:12px}td,th{border:1px solid #bbb;padding:2px 6px}</style>" + html)
    print(f"done in {res['runtime_s']:.0f} s: {HERE / f'report{suffix}.md'}")
    for c in comparisons:
        print(f"  {c['a']} vs {c['b']}: {c['verdict']} ({c['better_count']}/{len(c['metrics'])} better; worse: {c['worse'] or 'none'})")
    for c in ext["comparisons"]:
        print(f"  extremes: {c['a']} vs {c['b']}: {c['verdict']} ({c['better_count']}/{len(c['metrics'])} better)")
    if fr:
        for N, ps in fr["per_size"].items():
            for c in ps["comparisons"]:
                print(f"  faces {N}: {c['a']} vs {c['b']}: {c['verdict']} ({c['better_count']}/{len(c['metrics'])} better; worse: {c['worse'] or 'none'})")


def quick_summary(res: dict, pairs) -> str:
    """Verdict lines + compact table (means, wins/losses vs the references)."""
    lines = []
    print = lambda x="": lines.append(x)  # noqa: E731
    sp = res["split"]
    subj = pairs[0][0]
    refs = [b for a, b in pairs if a == subj]
    fr, ext = res.get("faces"), res["extremes"]
    print(f"split {sp['name']}: {len(sp['photos'])} photos, {len(sp['faces'])} faces; {res['runtime_s']:.0f} s; full report: report-{sp['name']}.md"
          if sp["name"] != "all" else f"all: {len(sp['photos'])} photos, {len(sp['faces'])} faces; {res['runtime_s']:.0f} s")
    print("VERDICTS (primary rule unchanged; faces and extremes are separate sections)")
    for c in res["comparisons"]:
        print(f"  photos      {c['a']} vs {c['b']}: {c['verdict']}  ({c['better_count']}/{len(c['metrics'])} better; worse: {', '.join(c['worse']) or 'none'})")
    if fr:
        for N, ps in fr["per_size"].items():
            for c in ps["comparisons"]:
                print(f"  faces {N:>3}   {c['a']} vs {c['b']}: {c['verdict']}  ({c['better_count']}/{len(c['metrics'])} better, {len(c['worse'])} worse)")
    if fr:
        nf = len(sp["faces"])
        k = len(fr["paired_metrics"])
        if 2 / 2**nf * k >= 0.05:
            print(f"  note: with {nf} faces the smallest possible Holm-adjusted p is {min(1, 2 / 2**nf * k):.2f}, so face verdicts "
                  "cannot become significant in this split; read the W/L columns")
    for c in ext["comparisons"]:
        print(f"  extremes    {c['a']} vs {c['b']}: {c['verdict'][:60]}  ({c['better_count']}/{len(c['metrics'])} better)")

    def comp(cs, a, b):
        return next(c for c in cs if c["a"] == a and c["b"] == b)

    rows = []  # (label, means dict, {ref: (wins, losses, verdict)})
    for m in [m for m in res["photo_metrics"] if not m.endswith("gain-strong") or m.startswith("rmse/nasanen")]:
        rows.append((f"photo {m}", {me: res["means"][me][m] for me in [subj] + refs},
                     {r: comp(res["comparisons"], subj, r)["metrics"][m] for r in refs}))
    if fr:
        for N, ps in fr["per_size"].items():
            for m in fr["primary"] + ["legib/det/gain-mild", "legib/pck/gain-mild"]:
                rows.append((f"face{N} {m}", {me: ps["means"][me][m] for me in [subj] + refs},
                             {r: comp(ps["comparisons"], subj, r)["metrics"][m] for r in refs}))
    for g, mets in ext["groups"].items():
        for m in mets:
            k = f"{g}:{m}"
            cs = {r: comp(ext["comparisons"], subj, r)["metrics"][k] for r in refs}
            rows.append((f"ext {k}", {subj: cs[refs[0]]["mean_a"], **{r: cs[r]["mean_b"] for r in refs}}, cs))
    w = max(len(r[0]) for r in rows)
    head = f"{'metric':<{w}} " + " ".join(f"{me[:9]:>9}" for me in [subj] + refs) + "  " + "  ".join(f"W/L vs {r[:8]:<8}" for r in refs)
    print(head)
    mark = {"better": "+", "worse": "-", "n.s.": " "}
    for label, mn, cs in rows:
        print(f"{label:<{w}} " + " ".join(f"{mn[me]:>9.4f}" for me in [subj] + refs) + "  " +
              "  ".join(f"{cs[r]['wins']:>3}/{cs[r]['losses']:<3}{mark.get(cs[r]['verdict'], ' ')}       " for r in refs))
    print("(+/- = significant better/worse after Holm; W/L = images where the method wins/loses)")
    return "\n".join(lines)


if __name__ == "__main__":
    main()
