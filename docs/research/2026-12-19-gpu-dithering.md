# Lattice: a GPU halftone for thermal heads

19 December 2026. Prototype: `tools/gpu-dither/dither.py`. Not wired into the renderer.

## Finding

This document was written for version 1 and revised on 20 December for version 11, the current `dither.py`. The sections from "The method as first written" to "Other things tried and dropped" describe version 1 and its measurements on my own six photos. They are kept as the record of why terms were added and then turned off. `tools/gpu-dither/ITERATIONS.md` has every step between.

Lattice is a 1-bit halftone computed as whole-image passes with no raster order. On the dev half of the independent evaluator's corpus (12 photos, 9 faces), under the evaluator's pre-registered rule, version 11 is better than Atkinson on 20 of 20 photo metrics, each significant, and worse on none. Against the repo's DBS the rule returns "not proven": 11 of 20 better, with ideal-printer RMSE and edge F1 worse. The sealed half was not run.

| Dev split, mean of 12 photos | Lattice v11 | Atkinson | DBS |
| --- | --- | --- | --- |
| RMSE, Näsänen eye, ideal dots | 0.0188 | 0.0484 | 0.0163 |
| RMSE, mild dot gain | 0.0384 | 0.0640 | 0.0555 |
| RMSE, strong dot gain | 0.1416 | 0.1521 | 0.1703 |
| SSIM | 0.8551 | 0.7554 | 0.8582 |
| MS-SSIM | 0.9792 | 0.9382 | 0.9787 |
| Edge F1 | 0.9503 | 0.8273 | 0.9637 |
| Face region SSIM, faces 24 dots wide | 0.9022 | 0.8491 | 0.9247 |
| Faces detected in the mild-gain print, 24 dots, of 18 | 9 | 6 | 0 |
| Area with no dot where the photo has detail | 0.0001 | 0.0444 | 0.0004 |

Method time for 576 x 800 on the M5 Ultra through MPS: 713 to 721 ms over four runs.

Nothing was printed. Every figure is from a simulated dot.

## Version 11

**Energy.** `E(b) = sum over printers g of v_g * sum over pixels of ((k * (P_g(b) - t))^2)`. `k` is the Näsänen eye filter of version 1, unchanged. `P_g` is the print model of version 1 at edge gain `g`. Two printers score the same dots: gain 0 at weight 0.8 and gain 0.05 at weight 0.2. Reason: the head's gain is not known, a bitmap tuned to one gain lost to Atkinson at another on the dev split, and this weight was the lowest tried at which every photo metric beat Atkinson with significance.

**Target.** The photo's darkness after an unsharp mask (`t + 0.5 * (t - Gaussian(t, sigma 0.7))`) and a soft knee. The knee maps tones that are not pure white or solid black into the range between the tone of 0.5 % dots and the tone of 0.5 % holes. Reason for the knee: least squares under a finite filter removes lone dots below a density near the filter's energy, so a 1 % tone printed as bare paper. Where the target density is within 0.06 of either end the search may move dots and may not add or remove them, for the same reason.

**Off by default.** The band-pass structure filter, the four contour filters and the global feature lift. On the dev split the lift cost 0.07 of edge F1 and each of the others lowered SSIM by 0.015 to 0.035. The code keeps them behind zero weights. The face lift inside supplied face boxes stays, at amount 0.5.

**Passes.**

1. Seed. One pass: target density against a 64 x 64 void-and-cluster threshold table, tiled with each row and column of tiles shifted by a hashed amount.
2. Anneal. 200 passes. Every pixel scores its toggle and its eight swaps as in version 1, plus `T * ln(u)`, `u` a hashed uniform number per pixel and pass. The lowest negative score in each 5 x 5 neighbourhood is applied. `T` falls linearly from 0.07 times the eye filter's autocorrelation at zero to zero. Reason: greedy descent from the seed stopped at a higher value of Lattice's own energy than the repo's DBS output had (0.02152 against 0.02106 RMS on `bath-576`, gain off). With annealing it reached 0.01911 at 300 passes.
3. Search. The greedy search of version 1, to convergence, at most 200 passes.

**Cost.** Method only, MPS, GPU synchronised: 576 x 800 in 713 to 721 ms (four runs), 832 x 1156 in 1137 ms (one run). Two runs were byte-identical on five inputs, including all-white, all-black and 7 x 5.

**Known costs of version 11.**

- Midtones between 40 % and 60 % are a maze of one-dot horizontal and vertical lines. Version 10 (one printer at gain 0.025, 300 annealing passes) draws checkerboard patches joined by short lines, as DBS does, and scores SSIM 0.8761 and mild-gain RMSE 0.0324, both better than version 11, with strong-gain RMSE 0.1520, level with Atkinson. `LATTICE_SET="robust=();anneal_passes=300"` selects it.
- My ramp script counts 49 tone reversals against 24 for DBS and 7 for Atkinson.
- On the evaluator's synthetic shadow patches the mild-gain RMSE is 0.0255 against Atkinson's 0.0192 and DBS's 0.0216. Atkinson prints those patches solid and scores 0.00 on the texture correlation beside it, where Lattice scores 0.51.

## What exists

Every entry below is a paper I located on the web during this work. I read the Pappas and Neuhoff paper and the Mao et al. paper in part. For the rest I read abstracts or listings only.

**Search against an eye model.**

- Analoui and Allebach, "Model-based halftoning using direct binary search", SPIE 1666, 1992. https://ui.adsabs.harvard.edu/abs/1992SPIE.1666...96A/abstract. Toggle and swap trials against an eye-filtered squared error. The repo's `dbs` is this, seeded from Floyd-Steinberg, visited in raster order.
- Lieberman and Allebach, "A dual interpretation for direct binary search and its implications for tone reproduction and texture quality", IEEE Trans. Image Processing 9(11), 2000. https://ieeexplore.ieee.org/document/877215. The cost of a trial move from the filter's autocorrelation. Lattice scores moves this way.
- Kim and Allebach, "Impact of HVS models on model-based halftoning", IEEE Trans. Image Processing 11(3), 2002. https://doi.org/10.1109/83.988959. Compares four eye models inside DBS. As summarised by Mao et al. below, Näsänen's gave the best halftones.
- Näsänen, "Visibility of halftone dot textures", IEEE Trans. Systems, Man, and Cybernetics 14(6), 1984. https://doi.org/10.1109/TSMC.1984.6313320.
- Mao, Sarkar, Ulichney and Allebach, "3D Halftoning", IS&T Electronic Imaging 2017. http://cv.ulichney.com/papers/2017-3D-halftoning-via-DBS.pdf. Gives the Näsänen filter in closed form with its constants and the taper at the cut-off. Lattice's eye filter is taken from here.

**Parallel and GPU search.**

- Chandu, Stanich, Trager and Wu, "A GPU implementation of color digital halftoning using the Direct Binary Search algorithm", ISCAS 2012. https://dblp.org/rec/conf/iscas/ChanduSTW12.html.
- Koge, Ito and Nakano, "A GPU Implementation of Clipping-Free Halftoning Using the Direct Binary Search", ICA3PP 2014. https://link.springer.com/chapter/10.1007/978-3-319-11197-1_5.
- Zhang and Allebach, "Quad-interleaved Block Level Parallel Direct Binary Search Algorithm", IS&T Electronic Imaging 2016. https://dblp.org/rec/conf/clrimg/ZhangA16.
- Luci, Wijaya and Babaei, "Differentiable Search Based Halftoning", Computer Graphics Forum 44(4), 2025. https://doi.org/10.1111/cgf.70173. The newest work I found. I read the listing only.

These partition the image so that moves applied together do not interact. Lattice does not use a fixed partition: it picks the best move in each neighbourhood and checks the result.

**Structure.**

- Pang, Qu, Wong, Cohen-Or and Heng, "Structure-aware halftoning", SIGGRAPH 2008. https://doi.org/10.1145/1360612.1360688. Adds an SSIM term to the tone term and optimises by simulated annealing.
- Chang, Alain and Ostromoukhov, "Structure-aware error diffusion", SIGGRAPH Asia 2009. https://doi.org/10.1145/1618452.1618508.
- Li and Mould, "Contrast-aware halftoning", Computer Graphics Forum 29(2), 2010. https://doi.org/10.1111/j.1467-8659.2009.01596.x.
- Schmaltz, Gwosdek, Bruhn and Weickert, "Electrostatic halftoning", Computer Graphics Forum 29(8), 2010. https://doi.org/10.1111/j.1467-8659.2010.01716.x. Dots as repelling charges, relaxed in parallel.
- Knox, "Edge enhancement in error diffusion", SPSE 42nd Annual Conference, 1989. I found this only as a reference in another paper's list (https://dl.acm.org/doi/10.1137/100790197) and did not read it. It is cited for the observation that error diffusion sharpens.

**Texture.**

- Ulichney, "Dithering with blue noise", Proc. IEEE 76(1), 1988. https://doi.org/10.1109/5.3288.
- Ulichney, "The void-and-cluster method for dither array generation", 1993. https://cv.ulichney.com/papers/1993-void-cluster.pdf.
- Lau, Arce and Gallagher, "Green-noise digital halftoning", Proc. IEEE 86(12), 1998. https://ieeexplore.ieee.org/document/735449/. Clusters dots on purpose so that dot gain distorts tone less.
- Li and Allebach, "Tone-dependent error diffusion", IEEE Trans. Image Processing 13(2), 2004. https://ieeexplore.ieee.org/document/1278335.

**Printer models.**

- Pappas and Neuhoff, "Printer models and error diffusion", IEEE Trans. Image Processing 4(1), 1995. http://www.eecs.northwestern.edu/~pappas/papers/pappas_tip95.pdf. The circular dot-overlap model: a round dot larger than the pitch covers part of each neighbouring site. Lattice's print model is a form of this.

**Features and faces.**

- Streit and Buchanan, "Importance Driven Halftoning", Computer Graphics Forum (Eurographics), 1998. https://diglib.eg.org/items/b89d7e85-657c-4c5d-bf37-788c244cd7bb. Ink is placed through a band-pass pyramid by an importance function, and line segments can replace dots as the mark. Read as an abstract.
- Kang, Lee and Chui, "Coherent line drawing", NPAR 2007. https://doi.org/10.1145/1274871.1274878. A smoothed edge-tangent field, and a difference of Gaussians taken across the tangent and averaged along it. Lattice's contour filters are a fixed-direction form of this.
- Winnemöller, Kyprianidis and Olsen, "XDoG: An eXtended difference-of-Gaussians compendium including advanced image stylization", Computers & Graphics 36(6), 2012. https://www.kyprianidis.com/p/cag2012/. A difference of Gaussians with a soft threshold gives black-and-white portraits whose features are solid shapes. Lattice's feature lift is the mild end of this.
- Mould and Grant, "Stylized black and white images from photographs", NPAR 2008. http://dl.acm.org/doi/10.1145/1377980.1377991. Listing only.
- Javid, Lord and Mould, "Graph-based Black and White Stylization", Computer Graphics Forum, 2026. https://onlinelibrary.wiley.com/doi/10.1111/cgf.70364. Stipples placed on an importance map, then labelled black or white by error diffusion on their graph. Abstract only.
- Wu, Peng and Yu, "YuNet: A Tiny Millisecond-level Face Detector", Machine Intelligence Research 20(5), 2023. https://doi.org/10.1007/s11633-023-1423-y. Model file from OpenCV Zoo, https://github.com/opencv/opencv_zoo/tree/main/models/face_detection_yunet, MIT licence, 232589 bytes.
- Bazarevsky, Kartynnik, Vakunov, Raveendran and Grundmann, "BlazeFace: Sub-millisecond Neural Face Detection on Mobile GPUs", 2019. https://arxiv.org/abs/1907.05047. Shipped in MediaPipe, Apache 2.0. Not run here.
- Apple Vision, `VNDetectFaceLandmarksRequest`. https://developer.apple.com/documentation/vision/vndetectfacelandmarksrequest. An operating-system API on iOS, no model to ship. Not run here.

I found no paper on halftoning that treats faces as such. The halftoning work above preserves structure in general, and the work that makes faces legible in pure black and white is stylisation, which gives up tone.

**Learned halftoning.**

- Xia, Hu, Liu and Wong, "Deep Halftoning with Reversible Binary Pattern", ICCV 2021. https://openaccess.thecvf.com/content/ICCV2021/html/Xia_Deep_Halftoning_With_Reversible_Binary_Pattern_ICCV_2021_paper.html.
- Jiang and others, "Efficient Halftoning via Deep Reinforcement Learning", IEEE Trans. Image Processing, 2023. https://doi.org/10.1109/TIP.2023.3318937.

I did not use a learned method. It would add model weights to a web view, and its tone curve could not be reset for a printer by changing one number.

## The method as first written (version 1)

Lattice minimises one energy over the dots `b` (1 = black):

```
E(b) = sum over views g, filters c, pixels x of
       v_g * w_c(x) * ((k_c * (P_g(b) - t_g))(x))^2
```

### Parts, with the reason for each

**Eye filter `k_0`.** Näsänen's contrast sensitivity at 203 dpi, 30 cm and 11 cd/m2, as the point spread `(A^2 + r^2)^(-3/2)` on the dot grid, cut at 10 dots with a one-dot taper, sum 1. Weight 1 everywhere. Reason: Kim and Allebach's comparison, and a viewing distance that is known for this product. The repo's DBS uses a Gaussian of sigma 1.2 dots.

**Print model `P`.** A white dot is covered in part by each black neighbour: `P(b) = 1 - (1 - b) * product over the 8 neighbours m of (1 - a_m * b_m)`. `a` is the share one edge neighbour covers, 0.035 by default. The corner share follows from the same round dot and is 0 at this size. Reason: thermal dots are larger than the pitch, so a method that assumes square dots prints dark. The product form is differentiable and local, which a shader needs.

**Two views.** The energy is the mean of two: the dots as printed (through `P`, against the photo) and the dots as placed (no gain, against the dot density that prints as the photo's tone). The density comes from a tone curve measured at start-up: 33 flat patches are dithered without gain and printed through `P`. Reason: the printed view alone was tried and gave coarser flat tints; the placed view keeps the texture of an ideal-dot halftone while the curve keeps the tone.

**Structure filter `k_1`.** A difference of Gaussians (sigma 0.5 and 1.5 dots), weighted per pixel by 0.25 times the photo's contrast over 3 x 3 (max minus min, 0..1). Reason: see "What the structure term does" below. The reason I designed it for is not the reason it stays.

**Contour filters `k_2` to `k_5`.** Four filters at 0, 45, 90 and 135 degrees. Each is a Gaussian of sigma 2 dots along its contour times a difference of Gaussians (0.5 and 1.5) across it. The photo's structure tensor (gradient of the photo blurred at sigma 0.7, products blurred at sigma 1.5) gives, per pixel, the direction of a contour and its strength `s = sqrt(l1 - l2)`. Filter `i` has weight `2 * s / (s + 0.1) * max(0, cos(2 * (angle - angle_i)))`. Reason: the eye filter and the round filter are indifferent to where along an outline a dot sits, so a jaw or a spectacle frame comes out as a scatter. Error averaged along a contour is error in the contour, and penalising it pulls dots into a chain along the outline. In enlarged face crops the jaw lines, spectacle frames and mouth lines are continuous with these filters and broken without. They cost SSIM (see the table of parts below).

**Feature lift on the target.** `t + a * d * |d| / (|d| + 0.05)`, where `d = t - Gaussian(t, sigma 3)` and `a = 0.5`, clamped. Reason: a pupil, a nostril or a mouth line on a small face is 1 to 3 dots wide and mid-grey after scaling. A faithful halftone gives it one or two scattered dots, which read as texture. The lift moves features of that size toward solid black or clear white and leaves small differences alone, because the gain rises with `|d|`. It is a deliberate departure from the photo, and it raises the eye error.

**Face boxes, optional.** Given boxes `[x, y, w, h]` in dots, the lift inside each is recomputed for that face: sigma `w / 12` (held to 2..5), amount `48 / w` (held to 0.5..2), fading to nothing over half a face width outside the box. Faces over 160 dots wide are skipped. Reason: the size of a feature follows from the size of the face, and without the box the method must use one size everywhere. The boxes can come from any detector upstream. The prototype reads a JSON file, or runs YuNet if OpenCV and the model file are present, and otherwise runs without. Only the box is used, not the landmarks.

**Unsharp mask on the target.** `t + 0.5 * (t - Gaussian(t, sigma 1.5))`, clamped. Reason: error diffusion sharpens as a side effect and a least-squares search does not. This step raised edge correlation in every configuration I ran.

### Passes

1. **Seed.** One pass. A dot is black where the target density exceeds a fixed integer hash of (x, y, seed). White noise at the right tone. No raster order, and no error diffusion to inherit worms from.
2. **Search.** Repeated until no move lowers the energy, at most 200 passes.
   - Per view, one convolution with the eye filter and one six-channel convolution with the structure filters give the filtered error. Two more give the gradient.
   - Every pixel scores its toggle and its eight swaps: first-order from the gradient, second-order from the filters' autocorrelation.
   - A pixel moves if its score is the best within 2 dots in each direction (a 5 x 5 min-pool).
   - The energy is recomputed. Each move is checked against the summed energy change in a 15 x 15 window around it, and undone if that did not fall.
   - If the total energy still rose, the pass is discarded and the min-pool radius grows by one.

Every step is a convolution, a pool or a per-pixel expression. The hash is uint32 arithmetic. Nothing depends on the order pixels are visited.

### Parameters

| Parameter | Value |
| --- | --- |
| Resolution, distance, luminance | 203 dpi, 30 cm, 11 cd/m2 |
| Eye filter cut-off | 10 dots |
| Dot gain (edge share) | 0.035 |
| Weight of placed view | 0.5 |
| Structure filter | sigma 0.5 minus sigma 1.5, radius 4, weight 0.25, contrast power 1 |
| Contour filters | 4 directions, weight 2, sigma 2 along, 0.5 minus 1.5 across, tensor sigmas 0.7 and 1.5, knee 0.1 |
| Feature lift | amount 0.5, sigma 3, knee 0.05 |
| Face lift | amount 1.0 at 48 dots, faces up to 160 dots |
| Unsharp mask | amount 0.5, sigma 1.5 |
| Search | at most 200 passes, min-pool radius 2 |
| Seed | 1 |

`--gain` sets the dot gain from the command line. `--gain 0` assumes square dots. `--faces` takes `auto`, `off` or a JSON file of boxes.

### Cost

Measured with `dither.py --batch`, time around the method only, GPU synchronised before and after, after one warm-up run. Apple M5 Ultra, torch on MPS. The range is over the runs stated.

| Image | Time | Search passes | Runs |
| --- | --- | --- | --- |
| 384 x 533 | 255 to 272 ms | 55 | 4 |
| 576 x 800 | 413 to 435 ms | 58 | 5 |
| 832 x 1156 | 661 to 766 ms | 60 | 4 |

The whole process for one 576 x 800 image, including Python start, the tone-curve calibration and the PNG write, took 1.31 s. The same image with `--device cpu` took 8893 ms. The CPU and GPU outputs were byte-identical for that image, and two GPU runs were byte-identical for all three.

Face detection is outside those times. YuNet on the CPU, on a copy enlarged three times, took 14 to 59 ms on the thirteen development images.

Before the contour filters and the lift the 576 x 800 image took 269 ms. On the six photos the mean time was 291 ms with the contour filters and 173 ms with them removed.

On the thirteen development images the repo's methods, run in Node from `server/public/render/dither.js`, took 8 to 16 ms (Atkinson) and 49 to 231 ms (DBS). Lattice took 183 to 529 ms in the same run.

## Measurements

### How

`tools/gpu-dither/dev.py` builds ten inputs in `tools/gpu-dither/dev/` (and measures the three face frames described below with them): `bath.jpg` at 384 and 576 wide, four scikit-image sample photos (astronaut, camera, cat, coffee), a ramp with steps, 16 flat patches, text and line art, and a zone plate. Atkinson and DBS are run through `baseline.mjs`, which loads the shipped `dither.js`. Each result is printed by a simulated round dot at 8 x 8 samples per site, at three radii: 0 (square, ideal), 0.60 and 0.72 pitches. Then:

- **Eye error**: RMS of the Gaussian-blurred (sigma 1.5 dots) difference from the photo, as % of full scale. Lower is better.
- **Tone error**: mean absolute difference after a sigma 8 blur, %. Lower is better.
- **SSIM**: of the print against the photo, both blurred at sigma 1.2. Higher is better.
- **Edge correlation**: correlation of the print's gradient with the photo's, both at sigma 1.0. Higher is better.
- **Texture**, on the flat patches: anisotropy of the spectrum (worms and stripes) and the share of power below 1/8 cycle per dot (grain). Lower is better for both.

The measuring filter is a Gaussian, not the Näsänen filter the method optimises. The measuring print model is a sampled disc, not the product model the method optimises. I wrote both the method and the measurements, so this is not an independent test.

### Six photos, mean

Lattice here runs without face boxes.

| Measure | Dot | Atkinson | DBS | Lattice |
| --- | --- | --- | --- | --- |
| Eye error % | ideal | 5.082 | 0.939 | 4.332 |
| Eye error % | 0.60 | 7.229 | 7.187 | 4.037 |
| Eye error % | 0.72 | 16.176 | 20.319 | 16.275 |
| Tone error % | ideal | 3.477 | 0.206 | 3.358 |
| Tone error % | 0.60 | 6.006 | 6.698 | 3.134 |
| Tone error % | 0.72 | 14.635 | 19.049 | 15.100 |
| SSIM | ideal | 0.785 | 0.887 | 0.787 |
| SSIM | 0.60 | 0.794 | 0.870 | 0.794 |
| SSIM | 0.72 | 0.757 | 0.755 | 0.734 |
| Edge correlation | ideal | 0.700 | 0.737 | 0.786 |
| Edge correlation | 0.60 | 0.704 | 0.739 | 0.787 |
| Edge correlation | 0.72 | 0.683 | 0.671 | 0.737 |
| Lone white dots % | | 0.815 | 1.851 | 1.457 |
| Lone black dots % | | 1.633 | 1.905 | 2.236 |

Per photo at radius 0.60: Lattice has lower eye error and tone error than both others on 6 of 6, and higher edge correlation than both on 6 of 6. Its SSIM is higher than Atkinson's on 4 of 6 and lower than DBS's on 6 of 6.

At radius 0.72 Atkinson has the lower eye error and tone error on 4 of 6. Atkinson discards a quarter of its error, which lightens the image, and that happens to offset heavy gain. Lattice set for that gain was not measured.

On the text and line-art image at radius 0.60, Atkinson has the lower eye error (2.612 against 2.949) and the higher SSIM (0.948 against 0.939). Edge correlation is 0.966 and 0.967.

Lattice beats Atkinson when its gain setting is near the printer's. Before the contour filters and the lift were added, Lattice with `gain = 0` measured 7.757 % eye error at radius 0.60 against Atkinson's 7.229. That run was not repeated with the current parts.

### The parts, on the six photos at radius 0.60

| Configuration | Eye error % | Tone error % | SSIM | Edge correlation | Faces found at 24 dots |
| --- | --- | --- | --- | --- | --- |
| Lattice | 4.037 | 3.134 | 0.794 | 0.787 | 9 of 9 |
| without contour filters | 4.078 | 3.267 | 0.809 | 0.794 | 7 of 9 |
| without feature lift | 3.728 | 3.100 | 0.805 | 0.747 | 8 of 9 |
| without either | 3.820 | 3.270 | 0.821 | 0.757 | 7 of 9 |

The last column is from the face test below. The two parts added for faces lower SSIM by 0.027 and raise eye error by 0.217 points. The lift raises edge correlation by 0.030 to 0.040.

### Low-resolution faces

`tools/gpu-dither/faces.py` fetches ten portraits from Wikimedia Commons, all marked public domain there: Lange's Migrant Mother, Einstein (Schmutzer, 1921), Sally Ride, Mae Jemison, Lincoln, Frederick Douglass, Katherine Johnson, Neil Armstrong, Kalpana Chawla and Ellison Onizuka. Their pages are recorded in `dev/portraits/sources.json`. YuNet finds a face on nine of the full-size photos. It finds none on the Lincoln, which is left out. The nine are scaled so that the detected face box is 24, 40 and 64 dots wide and tiled into three 384-wide frames. Each face is also cut out as its own image, twice the face width across, and dithered alone.

Measures, over the face boxes:

- **Feature correlation**: correlation of the simulated print with the photo in the band between Gaussians at 1/24 and 1/6 of the face width. Higher is closer to the photo.
- **Faces found**: the simulated print (radius 0.60, blurred at sigma 1 dot) is enlarged and given to YuNet. The count is the faces it finds.
- **Landmark error**: mean distance of the five landmarks it reports from those found on the full-size photo, as % of face width, over the faces found.

"Lattice + boxes" uses the boxes YuNet finds on the dithering input itself, as `dither.py` does. It found 9, 8 and 9 of the nine faces on the three frames, and 9, 9 and 9 on the close crops.

In the 384-wide frames, at radius 0.60:

| Face width | Measure | Atkinson | DBS | Lattice | Lattice + boxes |
| --- | --- | --- | --- | --- | --- |
| 24 | Faces found | 7 of 9 | 6 of 9 | 9 of 9 | 9 of 9 |
| 24 | Landmark error % | 7.361 | 10.104 | 8.049 | 7.828 |
| 24 | Feature correlation | 0.920 | 0.958 | 0.947 | 0.923 |
| 40 | Faces found | 9 of 9 | 9 of 9 | 9 of 9 | 9 of 9 |
| 40 | Landmark error % | 5.706 | 9.113 | 5.313 | 5.427 |
| 40 | Feature correlation | 0.974 | 0.991 | 0.980 | 0.963 |
| 64 | Faces found | 9 of 9 | 9 of 9 | 9 of 9 | 9 of 9 |
| 64 | Landmark error % | 4.716 | 4.704 | 4.136 | 4.646 |
| 64 | Feature correlation | 0.985 | 0.993 | 0.992 | 0.979 |

As close crops:

| Face width | Measure | Atkinson | DBS | Lattice | Lattice + boxes |
| --- | --- | --- | --- | --- | --- |
| 24 | Faces found | 6 of 9 | 6 of 9 | 8 of 9 | 8 of 9 |
| 24 | Landmark error % | 7.497 | 9.119 | 6.409 | 5.910 |
| 24 | Feature correlation | 0.912 | 0.954 | 0.943 | 0.919 |
| 40 | Faces found | 8 of 9 | 9 of 9 | 9 of 9 | 9 of 9 |
| 40 | Landmark error % | 5.140 | 6.632 | 5.339 | 5.119 |
| 40 | Feature correlation | 0.973 | 0.992 | 0.978 | 0.965 |
| 64 | Faces found | 9 of 9 | 9 of 9 | 9 of 9 | 9 of 9 |
| 64 | Landmark error % | 4.824 | 4.971 | 4.712 | 4.616 |
| 64 | Feature correlation | 0.985 | 0.994 | 0.992 | 0.978 |

What the tables support: at 24 dots a detector reads more Lattice faces than Atkinson or DBS faces. At 40 and 64 dots the three are within one face of each other. DBS has the highest feature correlation at every size, which is fidelity to the photo and is not the same thing as a legible face: DBS also has the fewest faces found at 24 dots. The face boxes lower feature correlation at every size and change the faces found by nothing, so the numbers give no reason to use them. The landmark errors are means over at most nine faces, and I draw nothing from them.

What I see in the enlarged sheets (`faces-24-closeup.png`, `faces-40-closeup.png`): at 24 dots Atkinson and DBS render eyes and mouths as a few scattered dots in a checkered field. Lattice renders eye sockets, brows and mouths as solid dark clusters with a clear outline of the face against the hair. With boxes the features are heavier and closer to a stencil, and on the darkest-skinned face at 24 dots the cheeks break into blotches. At 40 dots Lattice draws spectacle frames and jaw lines as continuous dot chains. This is my reading of screen enlargements, not of prints.

A contour-filter weight of 6 in place of 2 drew stripes in smooth skin. A feature lift of 1.0 in place of 0.5 raised the feature RMS error at 24 dots from 6.3 to 8.0 % and found the same 9 of 9.

### Flat patches

| Measure | Atkinson | DBS | Lattice |
| --- | --- | --- | --- |
| Anisotropy, mean | 0.412 | 0.486 | 0.071 |
| Anisotropy, worst patch | 1.317 | 1.127 | 0.141 |
| Low-frequency share, mean | 0.000 | 0.001 | 0.002 |
| Low-frequency share, worst patch | 0.001 | 0.003 | 0.008 |

Lattice's flat tints have no preferred direction. They have more low-frequency power than the other two, which is grain.

### What the round structure term does

These figures predate the contour filters and the feature lift.

I added the contrast-weighted band-pass term to hold edges. By my own measurements it does not. At `gain = 0` on five images, removing it raised SSIM from 0.838 to 0.873 and edge correlation from 0.695 to 0.713, and every variant I tried (weights 0.25 to 16, contrast power 1 and 2, a low-pass in place of the band-pass) scored below no term at all. The unsharp mask is what raises edge correlation: 0.685 to 0.721 at amount 0.5.

The term stays at a low weight (0.25) for a different reason. In enlarged crops of the bath and astronaut photos, faces rendered without it looked grainier to me, and with it smoother. That is one viewer's judgement of crops on a screen. The cost at this weight, on five images at radius 0.60, is 0.841 to 0.833 in SSIM and 3.037 to 3.379 in eye error. A structure term that the structure measurements dislike is a weak position, and it is the first thing a print test should settle.

### Other things tried and dropped

- A continuous relaxation before the search (projected gradient descent with a rising penalty on grey values, then a threshold). The search from the hashed seed reached the same measurements without it.
- A mix of two print models (gain 0 and 0.10) in place of the two views.

## Not verified

- **The sealed half of the evaluator's corpus** was not run. The dev-split figures above chose three settings (annealing schedule, unsharp sigma, printer weight), so they are optimistic by some amount I cannot state.
- **The maze texture of version 11** has not been seen on paper. Whether it reads as even grey or as a pattern at 30 cm is not known.
- **Face detection counts** on the dev split moved by up to 7 of 18 between runs that differed in settings unrelated to faces. I treat the column as noisy.
- **The annealing pass skips the per-move energy check.** The greedy search after it restores a local minimum, and I did not test schedules other than linear and one quadratic.
- **Nothing was printed.** Every figure comes from a simulated dot. The real head's dot gain is unknown, the default 0.035 is a guess, and the comparison with Atkinson turns on it.
- **The print model is not fitted to a thermal head.** Thermal heads also have heat history along the feed direction. The model has none.
- **No viewer study.** Judgements of crops are mine.
- **Faces**: nine portraits, all frontal or near it, studio or press photographs, one face each. No groups, profiles, children, snapshots or poor light. "Faces found" uses the same detector that located the faces, on a simulated print. It is a proxy for a person recognising a face, and not a test of one.
- **Face boxes**: whether they help is not shown. The measurements say no, and my reading of the sheets is mixed. Only YuNet was run. BlazeFace and Apple Vision were not.
- **Lincoln**: the detector found no face on that portrait, so it is in no table.
- **832-wide heads**: timed at 832 x 1156, not measured for quality.
- **Portability**: the method uses only convolutions, pools and per-pixel arithmetic, but no WebGPU or Metal port exists. CPU and GPU agreed bit for bit on one image. That is not a guarantee across devices, since float convolution order differs between back ends.
- **Convergence**: the search stops at a point where no toggle or 3 x 3 swap helps. It is a local minimum. How far it is from the best is not measured.
- **Citations**: located, as listed. Most were read as abstracts only.

## Files

- `tools/gpu-dither/dither.py`: the method and its command line.
- `tools/gpu-dither/dev.py`: development inputs, baselines, measurements, comparison sheets.
- `tools/gpu-dither/faces.py`: portraits, face frames and crops, face measurements, close-up sheets.
- `tools/gpu-dither/baseline.mjs`: runs the shipped `dither.js` on raw luminance.
- `tools/gpu-dither/exp.py`: parameter experiments.
- `tools/gpu-dither/crop.py`: side-by-side crops.
- `tools/gpu-dither/out/`, `tools/gpu-dither/dev/`: generated, ignored by git.

```
uv run --with torch --with numpy --with pillow python tools/gpu-dither/dither.py IN.png OUT.png
uv run --with torch --with numpy --with pillow python tools/gpu-dither/dither.py --batch IN_DIR OUT_DIR
uv run --with torch --with numpy --with pillow --with opencv-python-headless python tools/gpu-dither/dither.py --faces auto IN.png OUT.png
uv run --with torch --with numpy --with pillow --with scikit-image --with pooch python tools/gpu-dither/dev.py
uv run --with torch --with numpy --with pillow --with opencv-python-headless python tools/gpu-dither/faces.py
```
