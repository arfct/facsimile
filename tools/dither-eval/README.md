# dither-eval: an independent judge for 1-bit photo dithers

Tests whether a new dithering method is better than the production methods
(Atkinson, DBS, Floyd–Steinberg, Bayer, halftone) for Facsimile's thermal
printers, on images and eye/printer models the methods were not tuned on.

```sh
tools/dither-eval/run.sh                       # baselines only
tools/dither-eval/run.sh --new "uv run --with torch --with numpy --with pillow python tools/gpu-dither/dither.py"
tools/dither-eval/run.sh --new path/to/outputs # <dir>/384/<name>.png, <dir>/576/<name>.png
tools/dither-eval/run.sh --method other=CMD_OR_DIR --publish   # extra methods; publish contact/ via previewer
```

A command is run once per width (and once more on `corpus/faces/`, the
low-resolution face set, whose images are 384 × 288 or small crops) as `CMD --batch IN_DIR OUT_DIR` from the repo
root (or with `{in}`/`{out}` substituted). IN images are 8-bit grayscale PNGs
at final dot resolution (255 = white); OUT must be the same size, 0 = black
dot, 255 = white (anything < 128 counts as black; non-binary pixels are
reported under "Validation notes"). Writes `report.md`, `results.json` (every
per-image number) and `contact/` (sheets + `report.html`). About 85 s for the
baselines on Magritte (faces included; `--no-faces` skips them), plus the new
method's own runtime. First run also downloads the face photos and the
MediaPipe model (~1 min).

Files: `fetch_corpus.py` (corpus), `baselines.mjs` (runs the unmodified
production `server/public/render/dither.js` in Node via `vm` with a fake
`window`), `metrics.py`, `evaluate.py` (runner, statistics, report, sheets),
`faces_manifest.json` + `fetch_faces.py` (face corpus and landmarks),
`faces.py` (regions, face metrics, detector), `face_eval.py` (face
statistics, report section, face contact sheets), `make_extremes.py` +
`extremes.py` (extreme-tone set and metrics).
`corpus/`, `out/`, `contact/` are generated and git-ignored.

## Corpus (held out)

- **Photos (the statistical test set, n = 25):** Kodak Lossless True Color
  Image Suite kodim01–24 (from r0k.us) and scikit-image's `astronaut` (NASA,
  public domain; a face). Nothing in `tools/photos/` or the plan's waterfall
  photo is used, so a method tuned on those is not advantaged.
- **Synthetic (descriptive, not in the paired tests):** linear ramp 0..255;
  step wedge of 48×48 patches at luminance 254..230 and 1..25 plus pure 255/0;
  a text and line-art page with a zone plate; flat greys at darkness 2, 5, 10,
  25, 33, 50, 67, 75, 90, 95, 98 %.
- **Pipeline (as `render.js`):** scale RGB to W dots across (PIL Lanczos),
  luminance `0.2126 R + 0.7152 G + 0.0722 B` on sRGB code values, rounded to
  8 bits. W = 384 and 576. Every method, old and new, gets the same 8-bit PNG.

## Dev / test split and quick mode

While a method is being tuned against this judge, tune on `--split dev` and
judge once on `--split test`; the default (no flag) is still the full set.

- `splits.json` (committed, written by `make_splits.py`; do not edit by
  hand): photos: Kodak odd-numbered → dev (12), Kodak even-numbered +
  astronaut → test (13). Faces: all 22 manifest ids sorted by
  sha256("dither-eval-split:" + id), first 11 → dev, last 11 → test (9 and 10
  usable after the detector's skips). Synthetic tests (ramps, wedges, flats,
  text, the extreme-tone set) are shared by both halves.
- Under a split the method command receives only that split's photos and
  faces (hard-linked into `out/split/<split>/<set>/`), so test images never
  reach the tuned method; the baselines are scored on the same subset. All
  statistics, including faces, dead swaths and extreme tones, are computed on
  the subset. Outputs: `report-<split>.md`, `results-<split>.json`,
  `contact-<split>/` (published as `dither-eval-<split>`), all gitignored.
- `--quick`: no contact sheets, no sanity check, no publishing; prints only
  the verdict lines and a compact table (means of the method and references,
  wins/losses per image, + / − when significant after Holm). Full log in
  `out/quick-<split>.log`. `--split dev --quick` takes ~45 s wall clock on Magritte
  (about 25 s of it is the new method's four invocations); the face-detector ceiling is cached
  in `corpus/faces/ceiling_cache.json`.
- Concurrent runs share `out/` and are serialised with a lock on
  `out/.lock` (a second run waits and says so).
- Power: with 9–10 faces per half no face metric can pass Holm over 35 tests
  (the quick output says so); face results in a split are guidance (W/L),
  and photo verdicts need larger effects with n = 12–13.

## Low-resolution faces (held out)

Requirement: very low resolution faces should have features the dither
pattern supports. `faces_manifest.json` lists 22 Wikimedia Commons portraits
(PD / CC0 / CC BY / CC BY-SA; infants to elderly, light to dark skin, studio,
hard sun, side light, low-key, monochrome). `fetch_faces.py` re-checks each
licence against the Commons API, downloads (1920 px rendition at most), and
records URL, author, licence and sha256 in `corpus/faces/manifest.json`.
Faces the detector cannot find on the original are skipped and listed
(currently 3, leaving n = 19).

- **Ground truth:** MediaPipe Face Landmarker (`face_landmarker.task`
  float16 v1, 478 points incl. irises; code and model Apache-2.0) on the
  full-resolution original. Face width N = distance between points 234 and
  454 (cheek to cheek). Rendered with N = 24, 40, 64 dots, as a close crop
  (1.75 N × 2.25 N) and centred in a 384 × 288 frame (paper white outside the
  photo), with the corpus pipeline above (Lanczos of an exact source box, so
  landmarks map exactly to dot coordinates).
- **Regions:** convex hulls of each eye (+ iris), each brow, the nose and the
  lips, and a band along the face oval, each grown by max(1, N/24) dots and
  rasterised with 6× supersampling into fractional weights; `feat` = union.
- **Region fidelity:** the photo metrics (eye-filtered RMSE for every eye
  model × printer, SSIM on Näsänen-filtered images) computed on the whole
  image and pooled over a region's weights.
- **Legibility:** print model (ideal, mild gain) → Näsänen filter → crop the
  face window (the close-crop box) → bicubic upscale to 256 px → the same
  detector. `det` = face found; `pck` = share of the 160 region landmarks
  within 0.10 inter-ocular distances (outer eye corners 33–263) of the
  original's (0 when no face); `nme` = mean error / IOD over detected faces.
  The *ceiling* is the same pipeline on the original 8-bit dot image
  (Näsänen-filtered, and unfiltered).
- **Statistics:** per face size, n = faces (both placements averaged), the
  same tests as photos; Holm across the 35 face metrics (`legib/nme` is
  reported but not tested, it is undefined when no face is found).
  Face verdict BETTER = `better` on all of feat Näsänen and Mannos RMSE under
  ideal and mild printers and feat SSIM, `worse` on no non-strong-gain face
  metric (legibility included).

## Extreme tones and dead swaths (secondary, held out)

Requirement: "avoid huge swaths of pure white and black if there is any
detail in the image. Also something along the lines of the noise that exists
on cd encoding to avoid losing data through clipping at the extremes."
Added after the primary rule was fixed: **the pre-registered verdict rule and
its 20-metric Holm family are unchanged**; these metrics are reported in their
own section of `report.md` and under `extremes` in `results.json`, with the
same paired tests (Wilcoxon, bootstrap CI, wins/losses) and their own Holm
family per comparison. Code: `extremes.py`; synthetic set: `make_extremes.py`
(→ `corpus/extremes/`, gitignored, deterministic).

- **Dead swaths** (photos, both widths averaged; mild dot-gain print). A cell
  is white when the print has no ink there, black when it has the coverage of
  a fully inked neighbourhood. An 8 × 8-dot window (1 mm, 0.19° at 30 cm)
  that is all white or all black is *dead* if the original in that window has
  detail (std of darkness ≥ 4/255) or asks for at least 2 dots (white window)
  / 2 holes (black window). `dead/area` = share of the image covered by dead
  windows; `dead/detail/area` detail criterion only; `dead/white|black/area`;
  `dead/largest` = largest 8-connected dead region in dots (1 dot = 0.0157
  mm²). Lower is better.
- **Real highlights / shadows** (photos): pixels with darkness < 10 % (`hl`)
  or > 90 % (`sh`). `corr` = Pearson correlation between eye-filtered
  (Näsänen) printed darkness and eye-filtered target inside the mask (tracks
  variation, ignores offset; higher is better); `rmse/nasanen` pooled over the
  mask. A photo enters a metric only when the mask is ≥ 1 % of the image and
  the filtered target varies (std ≥ 0.004): n = 15 for highlights, 11 for
  shadows.
- **Synthetic textures:** 256 × 192, base darkness 2/4/6 % or 94/96/98 %,
  amplitude 1/2/3 %, a vertical sine (period 32 dots, ~1.3 cycles/degree) or
  smoothed noise (σ 3 dots, std = amp/2): 18 tests per side. `ext/corr` as
  above over the image minus a 16-dot margin; `ext/rmse/nasanen`.
- **End ramps:** 384 × 128, darkness 0–10 % and 90–100 % (26 8-bit codes
  each). `levels` = monotonic distinct printed levels (mean print per code
  column, a new level when it exceeds the running maximum by > 0.25 code; max
  26; reported for ideal, mild and strong gain); `onset` (hl: darkness of the
  first code with any ink; sh: darkness where the print becomes solid);
  `tone_mae`. Descriptive (one ramp per side, not tested).
- Summary label per comparison: *BETTER at the extremes* = `better` on
  `dead/area` and on every mild-gain correlation (photo hl, photo sh,
  synthetic hl, synthetic sh) and `worse` on none.
- The contact sheet adds the ramp halves, the 4 % / 96 % ± 2 % sine bars and
  a dead-swath overlay for kodim15.

## Units and target

Darkness d = 1 − lum/255 (0 paper, 1 black), the convention all production
methods (and DBS's own error term) use: the code value is treated as
reflectance. A halftone b ∈ {0,1}. All RMSEs are in darkness units.

## Viewing geometry

203 dpi → pitch 0.1251 mm. At 300 mm one dot subtends 0.0239°, so 41.9 dots
per degree; the head's Nyquist limit is 20.9 cycles/degree. Frequencies in
cycles/dot are multiplied by 41.9 to get cycles/degree.

## Metrics

**(a) HVS-filtered RMSE** — `RMSE(H*P(b), H*d)` for eye filter H and printer
model P. Five eye models, none of them the DBS objective (Gaussian σ = 1.2):

| model | definition | source |
|---|---|---|
| `nasanen` | H(f) = exp(−f / (c ln L + d)), c = 0.525, d = 3.91, L = 11 cd/m², f in cpd (the a·L^b gain drops out on normalising H(0) = 1) | Näsänen 1984, "Visibility of halftone dot textures", IEEE Trans. SMC 14(6):920–924; parameters as used by Kim & Allebach 2002, "Impact of HVS models on model-based halftoning", IEEE TIP 11(3):258–269 |
| `mannos` | A(f) = 2.6(0.0192 + 0.114f)·exp(−(0.114f)^1.1), held at its peak value below the peak (~8 cpd) so DC passes, normalised to 1 | Mannos & Sakrison 1974, IEEE Trans. Inf. Theory 20(4):525–536; low-pass modification as is usual for halftone error weighting (e.g. Sullivan, Ray & Miller 1991, IEEE Trans. SMC 21(1):33–38) |
| `g1.0`, `g1.5`, `g2.0` | Gaussian, σ in dots | generic; Analoui & Allebach 1992 use a Gaussian eye for DBS |

CSFs are applied in the frequency domain after 32-dot symmetric padding;
Gaussians by `scipy.ndimage.gaussian_filter` (mirror). Mannos–Sakrison is
still ~0.45 of peak at the head's Nyquist, so it weights near-Nyquist error
heavily (it is the model under which Bayer scores best and DBS loses to FS);
Näsänen falls to ~0.02 there. Keep both: they bracket how sharp an eye is.

**(b) Printer model** — circular dot overlap (Pappas & Neuhoff 1995,
"Printer models and error diffusion", IEEE TIP 4(1):66–80): each black dot
prints as a disc of radius r pitches; a cell's printed darkness is the
fraction of its area under any disc (exact, via a 512-entry 3×3 neighbourhood
table at 96×96 subsamples). Paper outside the image is white; ink is ideal
black. Two strengths, chosen from the brief's ~0.6–0.7 pitch and not measured
on a real printer:

| model | r (pitch) | r (mm) | α = r√2 | lone dot area | solid black covered |
|---|---|---|---|---|---|
| `ideal` | — | — | — | 1.00 | 1.000 |
| `gain-mild` | 0.62 | 0.078 | 0.88 | 1.21 | 0.97 |
| `gain-strong` | 0.71 | 0.089 | 1.00 | 1.58 | 1.000 |

Under dot gain every method prints darker; a method that does not compensate
is scored against the same target d, because the printed photo is what the
user sees. Strong gain mostly measures tone (Atkinson, which loses a quarter
of its error and so prints lighter midtones-to-highlights, gains from this),
so it is a stress test reported separately in the verdict.

**(c) Structure** — SSIM (Wang, Bovik, Sheikh & Simoncelli 2004, IEEE TIP
13(4):600–612; Gaussian window σ 1.5, K = 0.01/0.03, range 1) and MS-SSIM
(Wang, Simoncelli & Bovik 2003, Asilomar; 5 scales, standard weights,
2×2 mean downsampling, negative cs clipped to 0) between the Näsänen-filtered
halftone and the Näsänen-filtered original (ideal printer).

**(d) Tone** — *ramp*: column means of printed darkness over all 128 rows,
box-smoothed over 16 columns (two periods of the 8×8 screens), MAE against the
same-smoothed target, per printer. *Wedge*: MAE of patch mean printed
darkness vs target over the 50 highlight/shadow patches; *highlight_retention*
= fraction of luminance 230..254 patches (0.4–9.8 % dark) with ≥ 1 black dot;
*shadow_retention* = fraction of 1..25 patches with ≥ 1 white dot (and, under
strong gain, with any cell printed ≤ 90 % dark); *violations_pure* = black
dots in pure-white plus white dots in pure-black patches.

**(e) Edges** — on Näsänen-filtered images: Pearson correlation of Sobel
gradient magnitude (`grad_mag_corr`); magnitude-weighted mean cosine between
gradient vectors over the original's top-quartile gradients (`grad_cos`,
sign-sensitive). Canny (1986) at σ = 2 dots on the raw original and raw
halftone with one pair of absolute thresholds (80th/90th percentile of the
original's smoothed gradient) for both, F-score with a 2-dot match tolerance
(`edge_f1`, after Martin, Fowlkes & Malik 2004).

**(f) Texture** — on flat greys, rows 64..255 × central 256 columns (skips
error diffusion's start-up rows): Bartlett-averaged periodogram over 64×64
segments (Ulichney 1987, *Digital Halftoning*; Lau & Arce 2008, *Modern
Digital Halftoning*). `lowfreq_frac` = fraction of AC power below half the
principal frequency f_g = √g (g ≤ ½) or √(1−g) (ideal blue noise has none);
`aniso_db` = 10·log10 of the mean over annuli of var/mean² of power (annuli
with < 1 % of the pattern's variance are skipped; a blank or purely periodic
field gives nan; with 12 segments an isotropic pattern reads about −11 dB);
`flat_noise/*` = HVS RMSE on the flat; `flat_tone_err/*` = |mean − g|.

## Statistics and the verdict rule (fixed before any new method was seen)

Unit of analysis: the photo (n = 25), each value averaged over the 384 and
576 renderings (per-width numbers are in `results.json`). For NEW vs each of
Atkinson, DBS and FS, per photo metric: wins/losses, median paired
difference, two-sided Wilcoxon signed-rank p (Wilcoxon 1945), Holm-adjusted
across the 20 photo metrics of that comparison (Holm 1979), and a percentile
bootstrap 95 % CI of the median difference (10 000 resamples, seed 0; Efron &
Tibshirani 1993). A metric is `better`/`worse` when p_holm < 0.05 and the CI
excludes 0.

- **BETTER**: `better` on every primary metric — Näsänen and Mannos RMSE
  under the ideal and mild printers, and MS-SSIM — and `worse` on no photo
  metric outside the strong-gain set. Qualified as *robust to strong dot gain*
  if also not `worse` on any strong-gain metric.
- Otherwise **NOT PROVEN**. Synthetic tests (ramp, wedge, texture, text) are
  not in the verdict (n = 1 each) but are reported; a method that wins photos
  by dropping highlight dots or by drawing worms will show it there.

## Known limits

- Printer radii are assumed, not measured; a scan of a printed step wedge
  would calibrate r. Ink is modelled as perfectly black, paper perfectly white.
- The target treats sRGB code values as linear reflectance, as the
  production code does. A method that targets linear light will print lighter
  midtones and be scored as a tone error.
- Narrow eye models reward blank highlights (a lone dot's blurred error can
  exceed the missing 1–2 % tone): production DBS leaves 2 % flats blank.
  That is why the wedge and flat-tone numbers sit beside the RMSEs.
- Dead-swath thresholds (8 × 8 window, 4/255 detail floor, 2-dot tone floor)
  and the 10 % / 90 % extreme bands are choices, not calibrated against
  viewers. Correlation measures tracking of variation, not visibility: the
  1 % texture amplitude is below a ~2 % contrast threshold, so perfect
  tracking there is more than an eye needs. The detail floor also counts
  photo grain as detail.
- Face legibility uses a detector trained on photographs, not on halftones:
  it measures whether a machine sees the same face geometry, which correlates
  with but is not the same as people recognising features. At 24 dots it
  finds only 63 % of the eye-filtered *originals*, so legibility differences
  at 24 dots have little power (n = 19; binary outcomes). Detection is
  deterministic but the ceiling is tied to the 30 cm Näsänen model.
- Face regions use fixed margins; at 24 dots an eye region is a few dots,
  so region RMSE is dominated by how the pattern lands near the feature,
  which is exactly the property asked for but is noisy per face.
