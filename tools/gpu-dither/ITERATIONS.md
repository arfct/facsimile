# Lattice iterations

Each entry: the change, the numbers, the time. Until the judge's dev split
exists the numbers are from my own scripts:

- `ablate.py`: six dev photos and the face frames. `eye_i`/`eye_g` eye-filtered
  RMS error % (ideal dots / round dots r 0.60), `f1_i` Canny edge F1 at sigma 2
  dots, `ssim_i` SSIM of blurred print against blurred photo, `fssim24` SSIM
  over the face boxes at 24 dots, `fscore24` YuNet's mean confidence in the 18
  faces (9 in the frame, 9 close crops) of the simulated print, `ffound24` how
  many of the 18 score 0.6 or more.
- `extremes.py`: `dead_w`/`dead_k` % of image in a 15 x 15 window with no dot
  (no hole) where the photo has detail; `keep_hi`/`keep_lo` correlation of the
  print with a +-1.5 % texture at 2-10 % and 90-98 % (r 0.60); `wedge` adjacent
  1 % steps that fail to rise, of 24.

Times are the method only, 576 x 551 (`bath-576`), MPS, M5 Ultra.

## Baselines

| | eye_i | f1_i | ssim_i | eye_g | fssim24 | fscore24 | ffound24 | dead_w | dead_k | keep_hi | keep_lo | wedge |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| atkinson | see ablate.json | | | | | | | 0.342 | 3.740 | 0.177 | 0.154 | 24 |
| dbs | | | | | | | | 0.025 | 0.258 | 0.849 | 0.821 | 3 |

## 0. Previous version (judged)

White-noise seed, placed_weight 0.5, detail_weight 0.25, flow_weight 2.0,
sharpen 0.5, lift 0.5, hard clip.
dead_w 0.039, dead_k 0.214, keep_hi 0.804, keep_lo 0.913, wedge 2.
Judge: loses to Atkinson on edge F1 (0.784 against 0.814) and on face region
SSIM.

## 1. Ablation of each term (22:00-22:30)

Each term added alone to the eye-and-dot-gain core (knee off):

| setting | eye_i | f1_i | ssim_i | eye_g | fssim24 | ffound24 |
|---|---|---|---|---|---|---|
| core only | 3.826 | 0.845 | 0.834 | 3.256 | 0.959 | low (9 of 18) |
| + sharpen 0.5 | 3.826 | 0.841 | 0.829 | 3.327 | 0.949 | |
| + lift 0.5 | 3.908 | 0.841 | 0.827 | 3.406 | 0.940 | |
| + both | 4.026 | 0.823 | 0.818 | 3.555 | 0.913 | |
| + both + contour 0.5 | 4.079 | 0.815 | 0.816 | 3.598 | 0.909 | |
| + both + contour 1.0 | 4.091 | 0.804 | 0.811 | 3.611 | 0.906 | |
| + both + band-pass 0.25 | 4.301 | 0.797 | 0.804 | 4.078 | 0.888 | |

Findings: the band-pass term and the contour filters each lower edge F1 and
face SSIM; they are the cause of the judge's two losses. Sharpen and lift
together carry the face legibility. Weighting the as-placed view 1.0 (and the
as-printed view 0) raised f1_i by 0.02 and ssim_i by 0.02 with sharpen and lift
kept (0.834 / 0.841 at contour 0.5; 0.847 / 0.850 with contour off).

## 2. Version 2 (22:35), the current dither.py

- Seed thresholds from a 64 x 64 void-and-cluster blue-noise table.
- placed_weight 1.0, detail_weight 0, flow_weight 0 (both terms remain as
  options).
- Soft knee at the extremes: floor_density 0.01, knee_width 0.01, only where
  the photo is not pure white or solid black. TPDF noise optional, off: it
  changed keep_hi by 0.003.
- Lone-hole penalty optional, off: at weight 1.0 it cut filled-hole area
  (dead_k72 9.9 to 7.7) but dropped keep_lo from 0.911 to 0.492.

ablate: eye_i 4.047, f1_i 0.847, ssim_i 0.850, eye_g 3.603, f1_g 0.824,
fssim24 0.923, fscore24 0.754, ffound24 14 of 18 (knee off: 16 of 18).
extremes: dead_w 0.016, dead_k 0.128, keep_hi 0.903, keep_lo 0.927, wedge 0,
1 % step prints 0.0125, 99 % step prints 0.9900.
Time: 308 ms (was 413-435 ms with the contour filters).

## 3. Judge dev split, 22:43 to 23:13

From here the numbers are the judge's: `tools/dither-eval/run.sh --split dev
--quick --new "uv run --with torch --with numpy --with pillow python
tools/gpu-dither/dither.py"`, 12 photos and 9 faces, means. One setting was
changed per run through the `LATTICE_SET` environment variable. The raw output
of each run is in the scratch directory as `judge-TAG.txt`; `out/judge-dev-v9.txt`
and `out/judge-dev-v10.txt` are copies of two. I did not log the runs as I made
them. The rows below are read back from those files, and the setting for each
is what its tag encodes.

Columns: `ideal`, `mild`, `strong` are photo `rmse/nasanen` under the judge's
three print models. `fssim` is `face24 feat/ssim`. `det` is
`face24 legib/det/gain-mild`, over 18 faces, so one face is 0.056. `sh` is
`ext synthetic sh:ext/rmse/nasanen/gain-mild`. The verdict is the judge's
photo rule against Atkinson.

Baselines on this split: Atkinson ideal 0.0484, mild 0.0640, strong 0.1521,
SSIM 0.7554, MS-SSIM 0.9382, edge F1 0.8273, fssim 0.8491, det 0.3333, sh
0.0192. DBS: 0.0163, 0.0555, 0.1703, 0.8582, 0.9787, 0.9637, 0.9247, 0.0000,
0.0216.

| time | tag | setting | verdict | ideal | mild | strong | SSIM | MS-SSIM | edge F1 | fssim | det | sh |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 22:43 | v4 | version 2 as first judged on the split | NOT PROVEN | 0.0429 | 0.0233 | 0.1290 | 0.8369 | 0.9680 | 0.8595 | 0.8162 | 0.7222 | 0.0273 |
| 22:45 | g025 | gain 0.025 | BETTER | 0.0338 | 0.0304 | 0.1387 | 0.8392 | 0.9691 | 0.8640 | 0.8210 | 0.5556 | 0.0260 |
| 22:48 | g020 | gain 0.020 | BETTER | 0.0296 | 0.0345 | 0.1436 | 0.8401 | 0.9696 | 0.8645 | 0.8211 | 0.7222 | 0.0255 |
| 22:49 | g030 | gain 0.030 | BETTER | 0.0383 | 0.0266 | 0.1339 | 0.8382 | 0.9686 | 0.8601 | 0.8186 | 0.7222 | 0.0266 |
| 22:50 | v5 | gain 0.025, lift 0.25 | BETTER | 0.0330 | 0.0299 | 0.1398 | 0.8438 | 0.9726 | 0.8965 | 0.8364 | 0.7222 | 0.0259 |
| 22:50 | l0 | lift 0 | BETTER | 0.0325 | 0.0299 | 0.1410 | 0.8460 | 0.9747 | 0.9288 | 0.8516 | 0.7222 | 0.0266 |
| 22:51 | s0 | sharpen 0 | BETTER | 0.0325 | 0.0300 | 0.1408 | 0.8457 | 0.9741 | 0.9214 | 0.8465 | 0.5000 | 0.0259 |
| 22:52 | pure | no sharpen, no lift | BETTER | 0.0325 | 0.0302 | 0.1419 | 0.8456 | 0.9752 | 0.9461 | 0.8639 | 0.6111 | 0.0255 |
| 22:53 | v6 | lift 0 | BETTER | 0.0325 | 0.0299 | 0.1409 | 0.8461 | 0.9748 | 0.9293 | 0.8514 | 0.6111 | 0.0253 |
| 22:53 | rob | two-printer score | BETTER | 0.0309 | 0.0268 | 0.1252 | 0.8115 | 0.9691 | 0.9236 | 0.8311 | 0.7222 | 0.0247 |
| 22:56 | g0 | gain 0 | BETTER | 0.0167 | 0.0535 | 0.1660 | 0.8487 | 0.9760 | 0.9446 | 0.9192 | 0.3333 | 0.0222 |
| 22:58 | v7 | face lift lowered | BETTER | 0.0325 | 0.0299 | 0.1410 | 0.8462 | 0.9749 | 0.9303 | 0.9145 | 0.3889 | 0.0253 |
| 22:59 | fl50 | face lift 0.5 | BETTER | 0.0325 | 0.0299 | 0.1410 | 0.8462 | 0.9748 | 0.9301 | 0.8945 | 0.5556 | 0.0253 |
| 23:00 | fl100 | face lift 1.0 | BETTER | 0.0325 | 0.0299 | 0.1409 | 0.8461 | 0.9748 | 0.9293 | 0.8514 | 0.6111 | 0.0253 |
| 23:01 | d20 | viewing distance 20 cm | BETTER | 0.0350 | 0.0341 | 0.1553 | 0.8528 | 0.9688 | 0.9044 | 0.8915 | 0.7222 | 0.0266 |
| 23:01 | d40 | viewing distance 40 cm | BETTER | 0.0319 | 0.0286 | 0.1331 | 0.8198 | 0.9728 | 0.9376 | 0.8852 | 0.2778 | 0.0267 |
| 23:07 | pw50 | placed_weight 0.5 | BETTER | 0.0325 | 0.0291 | 0.1371 | 0.8301 | 0.9710 | 0.9270 | 0.8885 | 0.4444 | 0.0260 |
| 23:09 | v9 | face lift 0.5, conserve 0.06, blue-shift seed | BETTER | 0.0325 | 0.0299 | 0.1410 | 0.8464 | 0.9747 | 0.9321 | 0.8945 | 0.5556 | 0.0264 |
| 23:10 | ga4 | Gaussian detail term, weight 4 | BETTER | 0.0316 | 0.0286 | 0.1316 | 0.8138 | 0.9709 | 0.9378 | 0.8828 | 0.3333 | 0.0259 |
| 23:13 | er14 | eye filter cut at 14 dots | BETTER | 0.0323 | 0.0301 | 0.1413 | 0.8468 | 0.9749 | 0.9327 | 0.8944 | 0.5000 | 0.0261 |

Findings.

- Gain 0.035 printed lighter than the judge's ideal model allows: the ideal
  RMSE was no longer significantly below Atkinson's and the rule returned NOT
  PROVEN. Gain 0.025 passes it. Gain trades the ideal column against the mild
  and strong columns one for one.
- The global feature lift cost 0.07 of edge F1 (0.8640 to 0.9288). It is off.
  The lift inside face boxes stays and trades fssim against det.
- `det` moved between 0.33 and 0.72 on changes that should not touch faces
  (0.6111 to 0.3889 between v6 and v7 with the same photo numbers). I read
  differences under 0.15 in that column as noise.
- Every extra term (band-pass, Gaussian detail, two-printer score, placed
  weight 0.5) lowered SSIM by 0.015 to 0.035.

v9 time: 305 ms for 576 x 800.

## 4. Why the search stopped short of DBS (23:14 to 23:18)

With gain, sharpen, knee and conserve all off, Lattice minimises the same kind
of energy as the repo's DBS, and scored worse than it on SSIM (0.8479 against
0.8582). I measured my own energy (RMS of the eye-filtered error, Nasanen at
30 cm) on three dev images for both outputs.

| image | DBS output | Lattice search from its seed | Lattice search started from the DBS output |
|---|---|---|---|
| bath-576 | 0.02106 | 0.02152 | 0.02032 |
| camera-384 | 0.02129 | 0.02135 | 0.02065 |
| coffee-576 | 0.02122 | 0.02158 | 0.02054 |

DBS, which optimises a different filter, reached a lower value of Lattice's own
energy than Lattice did. The search was stopping in a worse local minimum, and
the starting point decided where. Tried on the same three images:

| change | bath-576 | time |
|---|---|---|
| none | 0.02152 | 148 ms |
| min-pool radius 1 | 0.02139 | 352 ms |
| min-pool radius 4 | 0.02173 | 94 ms |
| swaps up to 2 dots | 0.02153 | 220 ms |
| swaps up to 3 dots | 0.02165 | 289 ms |
| any improving move wins its neighbourhood, not the steepest | no gain on any of the three | |
| annealing, 100 passes, temperature 0.02 | 0.02037 | 247 ms |
| annealing, 100 passes, temperature 0.1 | 0.01959 | 256 ms |
| annealing, 100 passes, temperature 0.5 | 0.02037 | 255 ms |
| annealing, 150 passes, temperature 0.05 / 0.1 / 0.2 | 0.01945 / 0.01939 / 0.01970 | 350 ms |
| annealing, 300 passes, temperature 0.1 | 0.01911 | 570 ms |

Longer swaps and a different pick rule did nothing. Annealing took the energy
below DBS's.

## 5. Version 10: annealed search (23:20 to 23:37), the current dither.py

Change: the search starts with `anneal_passes` passes in which a move's score is
`delta + T * ln(u)`, with `u` a hashed uniform number per pixel and pass and `T`
falling linearly from `anneal_temp * q(0)` to zero (`q(0)` is the eye filter's
autocorrelation at zero, the energy scale of one dot). A move with a negative
score that is the lowest within the min-pool is applied. The per-move energy
check is skipped during these passes. The greedy search follows as before.
Second change: the unsharp mask is narrower and stronger (sigma 0.7, amount
0.5, from sigma 1.5, amount 0.25).

| time | tag | setting | verdict | ideal | mild | strong | SSIM | MS-SSIM | edge F1 | fssim | det | sh |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 23:20 | an150 | v9 + 150 annealing passes, temperature 0.07 | BETTER | 0.0331 | 0.0323 | 0.1511 | 0.8729 | 0.9792 | 0.9301 | 0.9051 | 0.6667 | 0.0262 |
| 23:20 | an150p | the same with gain, sharpen, knee, conserve off | NOT PROVEN | 0.0146 | 0.0587 | 0.1793 | 0.8772 | 0.9813 | 0.9605 | 0.9221 | 0.3889 | 0.0221 |
| 23:22 | an_g30 | gain 0.030 | BETTER | 0.0383 | 0.0276 | 0.1456 | 0.8713 | 0.9786 | 0.9278 | 0.9024 | 0.5000 | 0.0268 |
| 23:22 | an_g35 | gain 0.035 | NOT PROVEN | 0.0436 | 0.0233 | 0.1402 | 0.8696 | 0.9780 | 0.9240 | 0.9011 | 0.3889 | 0.0275 |
| 23:28 | an_g20 | gain 0.020 | BETTER | 0.0280 | 0.0373 | 0.1567 | 0.8745 | 0.9798 | 0.9327 | 0.9051 | 0.5000 | 0.0258 |
| 23:27 | an_s0 | sharpen 0 | BETTER | 0.0330 | 0.0327 | 0.1521 | 0.8731 | 0.9798 | 0.9483 | 0.9165 | 0.3889 | 0.0257 |
| 23:25 | an_s40 | sharpen 0.4, sigma 1.5 | BETTER | 0.0327 | 0.0325 | 0.1506 | 0.8714 | 0.9784 | 0.9165 | 0.8968 | 0.7222 | 0.0261 |
| 23:25 | an_s40b | sharpen 0.4, sigma 1.0 | BETTER | 0.0332 | 0.0322 | 0.1507 | 0.8726 | 0.9794 | 0.9346 | 0.9049 | 0.5556 | 0.0267 |
| 23:29 | an_ss07 | sharpen 0.5, sigma 0.7 | BETTER | 0.0329 | 0.0323 | 0.1511 | 0.8730 | 0.9795 | 0.9399 | 0.9077 | 0.5556 | 0.0261 |
| 23:31 | b_nk | an_ss07, knee off | BETTER | 0.0329 | 0.0323 | 0.1511 | 0.8731 | 0.9796 | 0.9382 | 0.9098 | 0.6111 | 0.0258 |
| 23:32 | b_c0 | an_ss07, conserve 0 | BETTER | 0.0325 | 0.0327 | 0.1515 | 0.8731 | 0.9797 | 0.9416 | 0.9098 | 0.5000 | 0.0252 |
| 23:37 | v10 | an_ss07 with 300 annealing passes | BETTER | 0.0331 | 0.0324 | 0.1520 | 0.8761 | 0.9801 | 0.9405 | 0.9101 | 0.4444 | 0.0266 |

Findings.

- Annealing raised photo SSIM from 0.8464 to 0.8729, above DBS's 0.8582 on 12
  of 12 dev photos, and MS-SSIM from 0.9747 to 0.9792. Against DBS the judge
  now counts 15 of 20 photo metrics better; the five worse are the four
  ideal-printer RMSE rows and edge F1.
- It cost the strong-gain column: 0.1410 to 0.1511, level with Atkinson's
  0.1521 (5 photos better, 7 worse at v10; it was 11 to 1). An annealed
  texture is more even, and even textures gain more ink under heavy dot gain.
  The judge still returns BETTER.
- With gain compensation off (an150p) Lattice beats DBS on the ideal printer
  too (0.0146 against 0.0163, 12 of 12) and reaches edge F1 0.9605 against
  0.9637, but loses the strong-gain column to Atkinson on 11 of 12. The ideal
  column and the gain columns cannot both be won with one bitmap.
- Unsharp sigma trades edge F1 against `det`. Sigma 0.7 kept more of both.
- 300 passes against 150: SSIM +0.0031, MS-SSIM +0.0006, own energy on
  bath-576 0.01932 to 0.01904, time 370 to 645 ms.
- `sh`, the one extremes row the judge marks worse than DBS: on flat 94, 96
  and 98 % patches the judge's mild model prints Lattice at 0.922, 0.938 and
  0.953 mean darkness. In that model a disc of radius 0.62 pitches does not
  fill the corners of its cell, so solid black prints below 1.0 and every hole
  moves the patch further from its target. Atkinson prints these patches
  solid. The row rewards removing the holes, and the texture correlation rows
  beside it (0.54 against Atkinson's 0.00) reward keeping them. I kept them.

v10 times, method only, MPS: 576 x 800 in 644 to 647 ms over five runs,
832 x 1156 in 913 ms, one run. Whole process for 576 x 800, `time -p`: 2.24 s
real. Two batch runs gave byte-identical files for five inputs (576 x 800,
832 x 1156, 7 x 5, all white, all black). All white stays all white and all
black all black.

Checked by eye at 4x and 6x: bath-576 crop, Katherine Johnson face crop, ramp
at light, middle and dark tones. Lattice's tints have no checkerboard patches
of the kind DBS shows at 25 % and 75 %, and no worms.

## 6. Version 11: two-printer score (23:40 to 00:05), the current dither.py

Change: `robust = (0.0, 0.05, 0.2)`. The search scores the same dots as two
printers would print them, one with square dots at weight 0.8 and one with
edge gain 0.05 at weight 0.2, both against the photo. This replaces the single
view at gain 0.025. `anneal_passes` went from 300 to 200 to pay for the second
view.

| time | tag | setting | verdict | ideal | mild | strong | SSIM | MS-SSIM | edge F1 | fssim | det | sh |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 23:45 | c_rob | v10 + robust (0, 0.05, 0.5) | BETTER 20/20 | 0.0287 | 0.0245 | 0.1203 | 0.8397 | 0.9764 | 0.9392 | 0.8894 | 0.5000 | 0.0266 |
| 23:45 | c_pw | v10 + placed_weight 0.5 | BETTER 16/20 | 0.0330 | 0.0320 | 0.1507 | 0.8734 | 0.9797 | 0.9397 | 0.9080 | 0.4444 | 0.0266 |
| 23:50 | d_rob35 | robust (0, 0.05, 0.35) | BETTER 20/20 | 0.0233 | 0.0303 | 0.1283 | 0.8461 | 0.9777 | 0.9424 | 0.8942 | 0.6111 | 0.0261 |
| 23:50 | d_rob20 | robust (0, 0.05, 0.2) | BETTER 20/20 | 0.0187 | 0.0383 | 0.1412 | 0.8568 | 0.9796 | 0.9476 | 0.9008 | 0.6111 | 0.0256 |
| 23:58 | d_rob15 | robust (0, 0.05, 0.15) | BETTER 17/20 | 0.0173 | 0.0420 | 0.1480 | 0.8621 | 0.9803 | 0.9516 | 0.9040 | 0.5000 | 0.0255 |
| 23:54 | d_rob10 | robust (0, 0.05, 0.1) | BETTER 16/20 | 0.0161 | 0.0468 | 0.1568 | 0.8686 | 0.9811 | 0.9517 | 0.9072 | 0.6111 | 0.0254 |
| 23:54 | d_rob3530 | robust (0, 0.035, 0.3) | BETTER 17/20 | 0.0190 | 0.0403 | 0.1480 | 0.8639 | 0.9804 | 0.9506 | 0.9052 | 0.5000 | 0.0257 |
| 00:02 | v11 | robust (0, 0.05, 0.2), 200 annealing passes | BETTER 20/20 | 0.0188 | 0.0384 | 0.1416 | 0.8551 | 0.9792 | 0.9503 | 0.9022 | 0.5000 | 0.0255 |

Findings.

- The weight of the gain-0.05 printer moves along one line: more weight lowers
  the strong and mild columns and raises the ideal column, and lowers SSIM.
- I chose weight 0.2 because it is the lowest weight tried at which the judge
  marks all 20 photo metrics significantly better than Atkinson, the strong
  column included (11 photos better, 1 worse). v10 split that column 5 to 7,
  which leaves no margin for the sealed half.
- Against v10: ideal 0.0331 to 0.0188 (DBS 0.0163), strong 0.1520 to 0.1416,
  edge F1 0.9405 to 0.9503, mild 0.0324 to 0.0384 (worse), SSIM 0.8761 to
  0.8551 (worse, and now 0.003 under DBS, 5 photos better and 7 worse).
- The midtone texture changed. Between 40 % and 60 % v11 draws a maze of
  one-dot horizontal and vertical lines, where v10 and DBS draw patches of
  checkerboard joined by short lines. A line keeps less edge per dot than a
  checkerboard, which is why the gain printer prefers it. I have not seen
  either on paper.
- My ramp script counts 49 tone reversals for v11 against 21 for v10 and 24
  for DBS (7 for Atkinson), and a largest drop of 0.761 % against 0.395 %.
- v10 is one setting away: `LATTICE_SET="robust=();anneal_passes=300"`.

v11 times, method only, MPS: 576 x 800 in 713 to 721 ms over four runs,
832 x 1156 in 1137 ms, one run. Two batch runs gave byte-identical files for
the same five inputs. Own checks: dead_w 0.005, dead_k 0.166, keep_hi 0.924,
keep_lo 0.931, wedge 0 of 24; face detector at 24 dots finds 16 of 18 without
boxes and 18 of 18 with them (Atkinson 13, DBS 12).
