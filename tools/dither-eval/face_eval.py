"""Low-resolution face evaluation: scoring, statistics, report section and
contact sheets. Called from evaluate.py; see README.md "Faces"."""

from __future__ import annotations

import json
import math
from functools import lru_cache
from pathlib import Path

import numpy as np
from PIL import Image

import faces as FA
import metrics as M

HERE = Path(__file__).resolve().parent
FACES = HERE / "corpus" / "faces"
SET = "faces"  # corpus/faces, out/methods/<m>/faces
PRIMARY = ["feat/rmse/nasanen/ideal", "feat/rmse/nasanen/gain-mild", "feat/rmse/mannos/ideal", "feat/rmse/mannos/gain-mild", "feat/ssim"]


@lru_cache(maxsize=1)
def meta() -> dict:
    return json.loads((FACES / "meta.json").read_text())


@lru_cache(maxsize=256)
def regions(name: str) -> dict:
    im = meta()["images"][name]
    conn = {k: [tuple(e) for e in v] for k, v in meta()["connections"].items()}
    return FA.region_weights(np.array(im["landmarks"]), tuple(im["shape"]), FA.margin_for(im["size"]), conn)


def lum_of(name: str) -> np.ndarray:
    return np.asarray(Image.open(FACES / f"{name}.png").convert("L"))


def score_face(args):
    method, name = args
    import evaluate as E

    lum = lum_of(name)
    im = meta()["images"][name]
    b, notes = E.load_dots(method, SET, name)
    if b.shape != lum.shape:
        return method, name, {"error": f"shape {b.shape} != {lum.shape}"}
    r = FA.region_metrics(lum, b, regions(name))
    r.update(FA.legibility_metrics(b, im["det_box"], np.array(im["landmarks"])))
    r.update(notes)
    return method, name, r


def ceiling_one(name: str):
    im = meta()["images"][name]
    return name, FA.ceiling(lum_of(name), im["det_box"], np.array(im["landmarks"]))


def cached_ceiling(names, pool) -> dict:
    """The ceiling depends only on the originals: cache it next to the face corpus."""
    import hashlib

    f = FACES / "ceiling_cache.json"
    key = hashlib.sha256((FACES / "meta.json").read_bytes() + Path(FA.__file__).read_bytes()).hexdigest()
    stored = json.loads(f.read_text()) if f.exists() else {}
    cache = stored.get("items", {}) if stored.get("key") == key else {}
    todo = [n for n in names if n not in cache]
    if todo:
        cache.update(dict(pool.map(ceiling_one, todo)))
        f.write_text(json.dumps({"key": key, "items": cache}))
    return {n: cache[n] for n in names}


def nanmean(xs):
    xs = [x for x in xs if not (isinstance(x, float) and math.isnan(x))]
    return float(np.mean(xs)) if xs else float("nan")


def evaluate(methods, pool, pairs, compare, face_ids=None) -> dict:
    """Score every face image for every method; aggregate per face size.
    face_ids: restrict to these faces (dev/test split); None = all."""
    mt = meta()
    keep = set(mt["faces"]) if face_ids is None else set(face_ids) & set(mt["faces"])
    names = sorted(n for n in mt["images"] if n.rsplit("-", 2)[0] in keep)
    raw = {}
    for me, name, r in pool.map(score_face, [(me, n) for me in methods for n in names], chunksize=2):
        raw.setdefault(me, {})[name] = r
    errors = [(me, n, r["error"]) for me in raw for n, r in raw[me].items() if "error" in r]
    if errors:
        raise SystemExit(f"invalid face outputs: {errors[:5]}")
    validation = {me: {n: r["non_binary_pixels"] for n, r in raw[me].items() if "non_binary_pixels" in r} for me in methods}
    validation = {k: v for k, v in validation.items() if v}
    ceil = cached_ceiling(names, pool)
    metric_names = [k for k in raw[methods[0]][names[0]] if k != "non_binary_pixels"]
    paired = [m for m in metric_names if not m.startswith("legib/nme")]
    fids = sorted(keep)
    out = {"n_faces": len(fids), "faces": fids, "sizes": list(FA.SIZES), "placements": list(FA.PLACEMENTS),
           "metrics": metric_names, "paired_metrics": paired, "primary": PRIMARY,
           "detector": mt["detector"], "per_size": {}, "validation": validation}
    for N in FA.SIZES:
        key = lambda f, pl: f"{f}-{N:02d}-{pl}"
        # unit of analysis: the face; average the two placements
        per_face = {me: {f: {m: nanmean([raw[me][key(f, pl)][m] for pl in FA.PLACEMENTS]) for m in metric_names} for f in fids} for me in methods}
        means = {me: {m: nanmean([per_face[me][f][m] for f in fids]) for m in metric_names} for me in methods}
        by_pl = {me: {pl: {m: nanmean([raw[me][key(f, pl)][m] for f in fids]) for m in metric_names} for pl in FA.PLACEMENTS} for me in methods}
        ck = list(next(iter(ceil.values())))
        ceiling = {pl: {k: nanmean([ceil[key(f, pl)][k] for f in fids]) for k in ck} for pl in FA.PLACEMENTS}
        comps = [compare(per_face, a, b, paired, primary=PRIMARY) for a, b in pairs]
        out["per_size"][str(N)] = {"means": means, "means_by_placement": by_pl, "ceiling": ceiling,
                                   "ceiling_per_image": {f: {pl: ceil[key(f, pl)] for pl in FA.PLACEMENTS} for f in fids},
                                   "per_face": per_face, "per_image": {me: {pl: {f: raw[me][key(f, pl)] for f in fids} for pl in FA.PLACEMENTS} for me in methods},
                                   "comparisons": comps}
    return out


# ------------------------------------------------------------------ report
def _f(v):
    return "nan" if isinstance(v, float) and math.isnan(v) else f"{v:.4f}" if isinstance(v, float) else str(v)


def report_lines(fr: dict, methods) -> list[str]:
    L = ["## Low-resolution faces", ""]
    man = json.loads((FACES / "manifest.json").read_text())
    lic = {}
    for f in man["faces"].values():
        lic[f["licence"]] = lic.get(f["licence"], 0) + 1
    L.append(
        f"Held-out set: {fr['n_faces']} Wikimedia Commons portraits ({', '.join(f'{k} {v}' for k, v in sorted(lic.items()))}; "
        f"skipped: {', '.join(man['skipped']) or 'none'}), list and licences in `faces_manifest.json` / `corpus/faces/manifest.json`. "
        "Each face is rendered with its cheek-to-cheek width at 24, 40 and 64 dots, as a close crop (1.75 × 2.25 face widths) "
        "and centred in a 384 × 288 frame. Landmarks: MediaPipe Face Landmarker (478 points, Apache-2.0) on the full-resolution "
        "original, mapped to dots. Regions: convex hulls of eyes (incl. irises), brows, nose and lips, and a band along the face "
        "oval, grown by max(1, N/24) dots; `feat` is their union. RMSE and SSIM are the photo metrics restricted to a region "
        "(filtering on the whole image). Legibility: the printed halftone (ideal or mild-gain printer) is Näsänen-filtered, the "
        "crop window is upscaled (bicubic) to 256 px and given to the same detector; `det` = face found, `pck` = fraction of the "
        "region landmarks within 0.10 inter-ocular distances of the original's (0 if no face), `nme` = mean error / inter-ocular "
        "distance over detected faces only. n = faces, each value averaged over the two placements.")
    L.append("")
    for N in fr["sizes"]:
        ps = fr["per_size"][str(N)]
        L += [f"### Faces {N} dots wide", ""]
        cols = ["feat/rmse/nasanen/ideal", "feat/rmse/nasanen/gain-mild", "feat/rmse/nasanen/gain-strong", "feat/rmse/mannos/ideal",
                "feat/rmse/g1.5/gain-mild", "feat/ssim", "legib/det/ideal", "legib/pck/ideal", "legib/nme/ideal",
                "legib/det/gain-mild", "legib/pck/gain-mild", "legib/nme/gain-mild"]
        L.append("| method | " + " | ".join(c.replace("feat/", "").replace("legib/", "").replace("rmse/", "") for c in cols) + " |")
        L.append("|---" * (len(cols) + 1) + "|")
        for me in methods:
            L.append(f"| {me} | " + " | ".join(_f(ps["means"][me][c]) for c in cols) + " |")
        ce = {k: nanmean([ps["ceiling"][pl][k] for pl in fr["placements"]]) for k in ps["ceiling"]["crop"]}
        L.append("| *original, Näsänen-filtered (ceiling)* | " + " | ".join(
            "" if not c.startswith("legib") else _f(ce[c.split("/")[1] + "/nasanen"]) for c in cols) + " |")
        L.append("| *original, unfiltered* | " + " | ".join(
            "" if not c.startswith("legib") else _f(ce[c.split("/")[1] + "/raw"]) for c in cols) + " |")
        L.append("")
        L.append("Per region (Näsänen RMSE, mild printer / SSIM):")
        L.append("")
        L.append("| method | " + " | ".join(f"{r}" for r in FA.REGION_NAMES) + " |")
        L.append("|---" * (len(FA.REGION_NAMES) + 1) + "|")
        for me in methods:
            L.append(f"| {me} | " + " | ".join(f"{ps['means'][me][f'{r}/rmse/nasanen/gain-mild']:.4f} / {ps['means'][me][f'{r}/ssim']:.3f}" for r in FA.REGION_NAMES) + " |")
        L.append("")
        L.append("Crop vs frame (feat Näsänen RMSE mild / legib pck mild): " + "; ".join(
            f"{me} " + ", ".join(f"{pl} {ps['means_by_placement'][me][pl]['feat/rmse/nasanen/gain-mild']:.4f}/{ps['means_by_placement'][me][pl]['legib/pck/gain-mild']:.2f}" for pl in fr["placements"])
            for me in methods) + ".")
        L.append("")
        show = PRIMARY + ["feat/rmse/nasanen/gain-strong", "feat/rmse/g1.5/ideal"] + [f"{r}/rmse/nasanen/gain-mild" for r in FA.REGION_NAMES] + \
            [f"{r}/ssim" for r in FA.REGION_NAMES] + ["legib/det/ideal", "legib/pck/ideal", "legib/det/gain-mild", "legib/pck/gain-mild"]
        for c in ps["comparisons"]:
            L.append(f"**{c['a']} vs {c['b']} ({N} dots): {c['verdict']}** — {c['better_count']}/{len(c['metrics'])} face metrics better; "
                     f"worse on: {', '.join(c['worse']) or 'none'}")
            L.append("")
            L.append("| metric | mean A | mean B | median diff | 95% CI | wins/losses | p | p_holm | |")
            L.append("|---|---|---|---|---|---|---|---|---|")
            for m in show:
                r = c["metrics"][m]
                L.append(f"| {m} | {r['mean_a']:.4f} | {r['mean_b']:.4f} | {r['median_diff']:+.4f} | [{r['ci95'][0]:+.4f}, {r['ci95'][1]:+.4f}] | "
                         f"{r['wins']}/{r['losses']} | {r['p']:.2g} | {r['p_holm']:.2g} | {r['verdict']} |")
            L.append("")
    L.append("Face verdict rule (fixed before any new method was seen): per face size, `better` on every primary face metric "
             "(region-union Näsänen and Mannos RMSE under the ideal and mild printers, and region-union SSIM) and `worse` on no "
             "face metric outside the strong-gain set (legibility included). Holm over the "
             f"{len(fr['paired_metrics'])} paired face metrics of one comparison. Every per-image number is in results.json (`faces`).")
    L.append("")
    if fr.get("validation"):
        L += ["Face validation notes: `" + json.dumps(fr["validation"]) + "`", ""]
    return L


# ------------------------------------------------------------------ contact sheets
def contact_sheets(methods, dest: Path, fr: dict) -> list[str]:
    from PIL import ImageDraw, ImageFont

    import evaluate as E

    try:
        font = ImageFont.truetype("/System/Library/Fonts/Menlo.ttc", 14)
    except OSError:
        font = ImageFont.load_default()
    mt = meta()
    files = []
    r_strong = M.GAIN_MODELS["gain-strong"]
    for N in FA.SIZES:
        for pl in FA.PLACEMENTS:
            rows = []
            for f in fr["faces"]:
                name = f"{f}-{N:02d}-{pl}"
                im = mt["images"][name]
                x0, y0, x1, y1 = im["det_box"]
                h, w = im["shape"]
                X0, Y0 = max(0, math.floor(x0)), max(0, math.floor(y0))
                X1, Y1 = min(w, math.ceil(x1)), min(h, math.ceil(y1))
                sl = (slice(Y0, Y1), slice(X0, X1))
                lum = lum_of(name)[sl]
                tiles = [("original", np.kron(lum, np.ones((3, 3), np.uint8)), "")]
                pi = fr["per_size"][str(N)]["per_image"]
                for me in methods:
                    b, _ = E.load_dots(me, SET, name)
                    r = pi[me][pl][f]
                    tag = f"pck {r['legib/pck/gain-mild']:.2f}" if r["legib/det/gain-mild"] else "no face"
                    tiles.append((me, np.kron((1 - b[sl]) * 255, np.ones((3, 3), np.uint8)).astype(np.uint8), tag))
                for me in methods:
                    b, _ = E.load_dots(me, SET, name)
                    tiles.append((f"{me[:9]} bleed", E.printed_preview(b[sl], r_strong), ""))
                rows.append((f, tiles))
            th = max(t[1].shape[0] for _, ts in rows for t in ts)
            tw = max(t[1].shape[1] for _, ts in rows for t in ts)
            pad, lab, head = 8, 18, 44
            ncol = len(rows[0][1])
            sheet = Image.new("L", (pad + ncol * (tw + pad), head + len(rows) * (th + 2 * lab + pad)), 205)
            d = ImageDraw.Draw(sheet)
            d.text((pad, 4), f"Faces {N} dots wide, {pl} placement ({'close crop' if pl == 'crop' else 'centred in 384x288 frame; detector window shown'}), "
                   f"3x nearest. Left: original + dots; right: simulated print, strong dot gain (r={r_strong} pitch).", fill=0, font=font)
            d.text((pad, 22), "Under each dot tile: legibility on the Näsänen-filtered mild-gain print (pck = landmarks within 0.1 IOD).", fill=0, font=font)
            for ri, (f, tiles) in enumerate(rows):
                Y = head + ri * (th + 2 * lab + pad)
                for ci, (label, img, tag) in enumerate(tiles):
                    X = pad + ci * (tw + pad)
                    d.text((X, Y), (f + " · " if ci == 0 else "") + label if ci else f"{f}", fill=0, font=font)
                    sheet.paste(Image.fromarray(img), (X, Y + lab))
                    if tag:
                        d.text((X, Y + lab + img.shape[0] + 1), tag, fill=0, font=font)
            fn = f"faces-{N:02d}-{pl}.png"
            sheet.save(dest / fn)
            files.append(fn)
    return files
