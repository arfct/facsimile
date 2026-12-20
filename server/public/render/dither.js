// Photo dithering for the renderer: a photo's luminance to 1-bit dots, by one
// of seven methods, with optional auto levels. A classic script, so it loads
// from a file:// URL in the apps' web views; it sets window.facsimileDither.
//
// The apps port this file for the FAX sheet's preview (ios/ShareUI/Dither.swift,
// android/.../Dither.kt). Given the same luminance the ports must give the same
// dots, so every step is plain float64 arithmetic in a fixed order, levels use
// an integer histogram, the halftone screen is ranked by integer keys, the eye
// filters in DBS and Von B are rounded to six decimals so no platform's exp()
// can disagree, and Von B's noise is an integer hash. tools/dither-fixtures
// holds luminance in and dots out; `npm run check` and the apps' unit tests
// compare against it. Rewrite the fixtures with `node scripts/dither-fixtures.mjs
// --write` and say so in the PR. The photo
// itself is scaled by each platform's own drawing code, so a preview and the
// print can differ by a dot here and there.
//
// docs/plans/2026-12-13-photo-dithering.md has the methods and the reasons.
(() => {
  // The order the FAX sheet's preview swipes through; the first is the
  // default. src/allow.json lists the same names for the sanitisers.
  const METHODS = ["atkinson", "dbs", "floyd-steinberg", "bayer", "halftone", "threshold", "von-b"];
  // A photo with no method named (a fax from an app before this file) prints
  // as the renderer always did.
  const LEGACY = "atkinson";

  // Stretches luminance so the darkest 1% is black and the lightest 1% white.
  // In place; returns whether it changed anything.
  function levels(lum) {
    const n = lum.length;
    if (!n) return false;
    const hist = new Int32Array(256);
    for (let i = 0; i < n; i++) hist[Math.min(255, Math.max(0, Math.floor(lum[i])))]++;
    let lo = 0;
    let hi = 255;
    let cum = 0;
    for (let b = 0; b < 256; b++) {
      cum += hist[b];
      if (cum * 100 > n) {
        lo = b;
        break;
      }
    }
    cum = 0;
    for (let b = 0; b < 256; b++) {
      cum += hist[b];
      if (cum * 100 >= n * 99) {
        hi = b + 1;
        break;
      }
    }
    if (hi - lo < 2) return false;
    const k = 255 / (hi - lo);
    for (let i = 0; i < n; i++) lum[i] = Math.min(255, Math.max(0, (lum[i] - lo) * k));
    return true;
  }

  // Error diffusion. kernel: [dx, dy, weight], weights over div.
  function diffuse(lum, w, h, kernel, div) {
    const l = Float64Array.from(lum);
    const out = new Uint8Array(w * h);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const i = y * w + x;
        const old = l[i];
        const v = old < 128 ? 0 : 255;
        if (v === 0) out[i] = 1;
        const err = (old - v) / div;
        for (const [dx, dy, k] of kernel) {
          const nx = x + dx;
          const ny = y + dy;
          if (nx >= 0 && nx < w && ny < h) l[ny * w + nx] += err * k;
        }
      }
    }
    return out;
  }
  const ATKINSON = [
    [1, 0, 1],
    [2, 0, 1],
    [-1, 1, 1],
    [0, 1, 1],
    [1, 1, 1],
    [0, 2, 1],
  ];
  const FLOYD = [
    [1, 0, 7],
    [-1, 1, 3],
    [0, 1, 5],
    [1, 1, 1],
  ];

  // Threshold, for line art and text: black below mid-grey, no dithering.
  function cut(lum, w, h) {
    const out = new Uint8Array(w * h);
    for (let i = 0; i < w * h; i++) if (lum[i] < 128) out[i] = 1;
    return out;
  }

  // A threshold matrix of ranks 0..n²-1: a pixel is black when its
  // luminance is below (rank + 0.5) / n² × 255.
  function threshold(lum, w, h, ranks, n) {
    const out = new Uint8Array(w * h);
    const cells = n * n;
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const t = ((ranks[(y % n) * n + (x % n)] + 0.5) / cells) * 255;
        if (lum[y * w + x] < t) out[y * w + x] = 1;
      }
    }
    return out;
  }

  // Bayer's 8×8 ordered matrix.
  const BAYER = (() => {
    let m = [0];
    let n = 1;
    while (n < 8) {
      const next = new Array(4 * n * n);
      for (let y = 0; y < n; y++) {
        for (let x = 0; x < n; x++) {
          const v = 4 * m[y * n + x];
          next[y * 2 * n + x] = v;
          next[y * 2 * n + x + n] = v + 2;
          next[(y + n) * 2 * n + x] = v + 3;
          next[(y + n) * 2 * n + x + n] = v + 1;
        }
      }
      m = next;
      n *= 2;
    }
    return m;
  })();

  // A clustered-dot screen at 45°: in the rotated coordinates u = x - y and
  // v = x + y each 8×8 tile holds two dots, which grow from their centres as
  // the image darkens. On a 203 dpi head the dots are 5.7 dots apart, about
  // 36 lines per inch, a newspaper's screen.
  const HALFTONE = (() => {
    const keys = [];
    for (let y = 0; y < 8; y++) {
      for (let x = 0; x < 8; x++) {
        const du = ((((x - y) % 8) + 8) % 8) - 4;
        const dv = ((x + y) % 8) - 4;
        keys.push([du * du + dv * dv, y * 8 + x]);
      }
    }
    keys.sort((a, b) => a[0] - b[0] || a[1] - b[1]);
    const ranks = new Array(64);
    // Centres first: the nearest pixel turns black at the lightest grey.
    keys.forEach(([, i], pos) => {
      ranks[i] = 63 - pos;
    });
    return ranks;
  })();

  // Direct binary search (Analoui and Allebach 1992): starting from
  // Floyd–Steinberg, toggle a dot or swap it with a neighbour wherever that
  // brings the dots, as the eye blurs them, closer to the photo; repeat until
  // a pass changes nothing, at most PASSES times. The eye is a Gaussian of
  // sigma 1.2 dots; CPP is its autocorrelation.
  const SIGMA = 1.2;
  const R = 6;
  const PASSES = 8;
  const SIDE = 2 * R + 1;
  const CPP = (() => {
    const c = new Float64Array(SIDE * SIDE);
    for (let dy = -R; dy <= R; dy++) {
      for (let dx = -R; dx <= R; dx++) {
        const e = Math.exp(-(dy * dy + dx * dx) / (4 * SIGMA * SIGMA));
        c[(dy + R) * SIDE + dx + R] = Math.round(e * 1e6) / 1e6;
      }
    }
    return c;
  })();

  function dbs(lum, w, h) {
    const out = diffuse(lum, w, h, FLOYD, 16);
    const n = w * h;
    const e = new Float64Array(n);
    for (let i = 0; i < n; i++) e[i] = out[i] - (1 - lum[i] / 255);
    // err = e convolved with CPP.
    const err = new Float64Array(n);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const v = e[y * w + x];
        if (v === 0) continue;
        for (let ky = -R; ky <= R; ky++) {
          const qy = y + ky;
          if (qy < 0 || qy >= h) continue;
          for (let kx = -R; kx <= R; kx++) {
            const qx = x + kx;
            if (qx < 0 || qx >= w) continue;
            err[qy * w + qx] += v * CPP[(ky + R) * SIDE + kx + R];
          }
        }
      }
    }
    const c0 = CPP[R * SIDE + R];
    const add = (py, px, a) => {
      out[py * w + px] ^= 1;
      for (let ky = -R; ky <= R; ky++) {
        const qy = py + ky;
        if (qy < 0 || qy >= h) continue;
        for (let kx = -R; kx <= R; kx++) {
          const qx = px + kx;
          if (qx < 0 || qx >= w) continue;
          err[qy * w + qx] += a * CPP[(ky + R) * SIDE + kx + R];
        }
      }
    };
    for (let pass = 0; pass < PASSES; pass++) {
      let changed = 0;
      for (let y = 0; y < h; y++) {
        for (let x = 0; x < w; x++) {
          const i = y * w + x;
          // a0: the change in darkness if this dot flips.
          const a0 = out[i] ? -1 : 1;
          let best = c0 + 2 * a0 * err[i];
          let by = 0;
          let bx = 0;
          let swap = false;
          if (best >= 0) best = 0;
          for (let dy = -1; dy <= 1; dy++) {
            for (let dx = -1; dx <= 1; dx++) {
              if (dy === 0 && dx === 0) continue;
              const ny = y + dy;
              const nx = x + dx;
              if (ny < 0 || ny >= h || nx < 0 || nx >= w) continue;
              const j = ny * w + nx;
              if (out[j] === out[i]) continue;
              const d = 2 * c0 - 2 * CPP[(dy + R) * SIDE + dx + R] + 2 * a0 * (err[i] - err[j]);
              if (d < best) {
                best = d;
                by = dy;
                bx = dx;
                swap = true;
              }
            }
          }
          if (best < 0) {
            changed++;
            add(y, x, a0);
            if (swap) add(y + by, x + bx, -a0);
          }
        }
      }
      if (!changed) break;
    }
    return out;
  }

  // Von B: direct binary search for a thermal head, a sequential port of the
  // reference in tools/gpu-dither/dither.py (docs/research/
  // 2026-12-19-gpu-dithering.md has the reasons and the measurements). It
  // lowers one energy: the squared error between the dots and the photo as
  // Näsänen's eye sees them at 203 dpi and 30 cm, scored as two printers would
  // print the same dots, one with square dots (weight 0.8) and one whose black
  // dot darkens each white edge-neighbour by 0.05 (weight 0.2). The photo is
  // first sharpened a little, and away from paper white and solid black a soft
  // knee keeps it between the tones of 0.5% dots and 0.5% holes, so a light
  // sky keeps a few dots and a shadow a few holes. Floyd–Steinberg gives the
  // first dots; then every dot is offered a toggle and a swap with each of its
  // eight neighbours, VB_ANNEAL passes taking a move that costs up to a
  // falling temperature times a hashed number between 0 and 2, then greedy
  // passes until nothing pays (at most VB_PASSES). Only blocks near a change
  // are searched again.
  //
  // In units where a lone dot's own cost is 1. VB_C is the eye filter's
  // autocorrelation out to VB_R dots. The eye filter is sampled with sqrt and
  // division only, both exact in IEEE arithmetic, and rounded to six decimals.
  // Math's functions held locally: a global lookup in a hot loop is slow in
  // node's vm, where the fixtures and the evaluation run this file.
  const { ceil, floor, imul, max, min, sqrt } = Math;
  const VB_A = 1.288497; // Näsänen's spread in dots: h(r) ∝ (A² + r²)^-3/2
  const VB_EYE = 5;
  const VB_R = 2 * VB_EYE;
  const VB_SIDE = 2 * VB_R + 1;
  const VB_GAIN = 0.05;
  const VB_W1 = 0.8;
  const VB_W2 = 0.2;
  const VB_SHARPEN = 0.5;
  // A Gaussian of sigma 0.7, from the centre out, for the unsharp mask.
  const VB_BLUR = [0.569844, 0.2054, 0.009619, 0.000059];
  const VB_FLOOR = 0.005;
  const VB_KNEE = 0.005;
  const VB_CONSERVE = 0.06;
  const VB_ANNEAL = 6;
  const VB_TEMP = 0.07;
  const VB_PASSES = 40;
  const VB_B = 16;
  // Edge neighbours, [dy, dx]: right, left, down, up.
  const VB_NB = [
    [0, 1],
    [0, -1],
    [1, 0],
    [-1, 0],
  ];
  const VB_EYE_H = (() => {
    const n = VB_EYE;
    const s = 2 * n + 1;
    const h = new Float64Array(s * s);
    for (let dy = -n; dy <= n; dy++) {
      for (let dx = -n; dx <= n; dx++) {
        const r2 = dy * dy + dx * dx;
        const r = sqrt(r2);
        const taper = min(1, max(0, n + 1 - r));
        const d = VB_A * VB_A + r2;
        h[(dy + n) * s + dx + n] = taper / (d * sqrt(d));
      }
    }
    const top = h[n * s + n];
    for (let i = 0; i < s * s; i++) h[i] = Math.round((h[i] / top) * 1e6) / 1e6;
    return h;
  })();
  // The eye filter's energy, the autocorrelation's peak before it is scaled to 1.
  const VB_C0 = (() => {
    let s = 0;
    for (let i = 0; i < VB_EYE_H.length; i++) s += VB_EYE_H[i] * VB_EYE_H[i];
    return s;
  })();
  const VB_C = (() => {
    const n = VB_EYE;
    const s = 2 * n + 1;
    const h = VB_EYE_H;
    const c = new Float64Array(VB_SIDE * VB_SIDE);
    for (let oy = -VB_R; oy <= VB_R; oy++) {
      for (let ox = -VB_R; ox <= VB_R; ox++) {
        let acc = 0;
        for (let y = -n; y <= n; y++) {
          const y2 = y + oy;
          if (y2 < -n || y2 > n) continue;
          for (let x = -n; x <= n; x++) {
            const x2 = x + ox;
            if (x2 < -n || x2 > n) continue;
            acc += h[(y + n) * s + x + n] * h[(y2 + n) * s + x2 + n];
          }
        }
        c[(oy + VB_R) * VB_SIDE + ox + VB_R] = acc;
      }
    }
    for (let i = 0; i < c.length; i++) c[i] = c[i] / VB_C0;
    return c;
  })();
  const vbC = (dy, dx) =>
    dy < -VB_R || dy > VB_R || dx < -VB_R || dx > VB_R ? 0 : VB_C[(dy + VB_R) * VB_SIDE + dx + VB_R];
  // A toggle's footprint on the gain printer, by its edge neighbours: the
  // white ones (bits of `white`, in VB_NB's order) darken by GAIN, and the
  // dot itself changes by 1 - GAIN × (black neighbours). VB_K[m] is that
  // footprint convolved with VB_C, VB_KS wide; VB_FCF[m] its own energy.
  // m = white × 5 + black.
  const VB_KR = VB_R + 1;
  const VB_KS = 2 * VB_KR + 1;
  const VB_K = [];
  // VB_C on VB_K's grid, zero at the rim.
  const VB_CK = new Float64Array(VB_KS * VB_KS);
  for (let dy = -VB_R; dy <= VB_R; dy++) {
    for (let dx = -VB_R; dx <= VB_R; dx++)
      VB_CK[(dy + VB_KR) * VB_KS + dx + VB_KR] = VB_C[(dy + VB_R) * VB_SIDE + dx + VB_R];
  }
  const VB_FCF = new Float64Array(80);
  for (let m = 0; m < 80; m++) {
    const white = floor(m / 5);
    const black = m % 5;
    const pts = [[0, 0, 1 - VB_GAIN * black]];
    for (let k = 0; k < 4; k++) if (white & (1 << k)) pts.push([VB_NB[k][0], VB_NB[k][1], VB_GAIN]);
    const k = new Float64Array(VB_KS * VB_KS);
    for (let dy = -VB_KR; dy <= VB_KR; dy++) {
      for (let dx = -VB_KR; dx <= VB_KR; dx++) {
        let acc = 0;
        for (const [py, px, f] of pts) acc += f * vbC(dy - py, dx - px);
        k[(dy + VB_KR) * VB_KS + dx + VB_KR] = acc;
      }
    }
    let e = 0;
    for (const [py, px, f] of pts) e += f * k[(py + VB_KR) * VB_KS + px + VB_KR];
    VB_K.push(k);
    VB_FCF[m] = e;
  }
  // Box mean over (2r + 1)² with edges repeated, separable, in place order:
  // rows, then columns.
  function vbBox(a, w, h, r) {
    const tmp = new Float64Array(w * h);
    const out = new Float64Array(w * h);
    const k = 1 / (2 * r + 1);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        let s = 0;
        for (let d = -r; d <= r; d++) s += a[y * w + min(w - 1, max(0, x + d))];
        tmp[y * w + x] = s * k;
      }
    }
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        let s = 0;
        for (let d = -r; d <= r; d++) s += tmp[min(h - 1, max(0, y + d)) * w + x];
        out[y * w + x] = s * k;
      }
    }
    return out;
  }

  // Whether the photo holds anything near an extreme, 0..1. a is the
  // distance from it (darkness for white). Flat pixels near the extreme are
  // read over 15 × 15: if their mean plus twice their deviation passes 0.3%
  // there is detail to keep. Paper white beside a black stroke reads 0.
  function vbPresent(a, w, h) {
    const n = w * h;
    const hi = new Float64Array(n);
    const lo = new Float64Array(n);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        let mx = -1;
        let mn = 2;
        for (let d = -2; d <= 2; d++) {
          const v = a[y * w + min(w - 1, max(0, x + d))];
          if (v > mx) mx = v;
          if (v < mn) mn = v;
        }
        hi[y * w + x] = mx;
        lo[y * w + x] = mn;
      }
    }
    const wt = new Float64Array(n);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        let mx = -1;
        let mn = 2;
        for (let d = -2; d <= 2; d++) {
          const j = min(h - 1, max(0, y + d)) * w + x;
          if (hi[j] > mx) mx = hi[j];
          if (lo[j] < mn) mn = lo[j];
        }
        const i = y * w + x;
        if (a[i] < 0.25 && mx - mn < 0.2) wt[i] = 1;
      }
    }
    const b = vbBox(a, w, h, 1);
    const wb = new Float64Array(n);
    const wbb = new Float64Array(n);
    for (let i = 0; i < n; i++) {
      wb[i] = wt[i] * b[i];
      wbb[i] = wt[i] * b[i] * b[i];
    }
    const gw = vbBox(wt, w, h, 7);
    const m1 = vbBox(wb, w, h, 7);
    const m2 = vbBox(wbb, w, h, 7);
    const out = new Float64Array(n);
    for (let i = 0; i < n; i++) {
      if (gw[i] <= 0.02) continue;
      const mu = m1[i] / gw[i];
      const v = max(0, m2[i] / gw[i] - mu * mu);
      const q = min(1, max(0, (mu + 2 * sqrt(v) - 0.003) / 0.007));
      out[i] = q * q * (3 - 2 * q);
    }
    return out;
  }

  // A soft floor at lo: lo + b × softplus((s - lo) / b), with softplus made
  // of a parabola between -1 and 1, so it needs no exp().
  function vbSoft(x) {
    if (x <= -1) return 0;
    if (x >= 1) return x;
    return ((x + 1) * (x + 1)) / 4;
  }

  // The target darkness 0..1: an unsharp mask, then the knee.
  function vbTarget(lum, w, h) {
    const n = w * h;
    const t0 = new Float64Array(n);
    for (let i = 0; i < n; i++) t0[i] = 1 - lum[i] / 255;
    const r = VB_BLUR.length - 1;
    const tmp = new Float64Array(n);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        let s = VB_BLUR[0] * t0[y * w + x];
        for (let d = 1; d <= r; d++) s += VB_BLUR[d] * (t0[y * w + max(0, x - d)] + t0[y * w + min(w - 1, x + d)]);
        tmp[y * w + x] = s;
      }
    }
    const s = new Float64Array(n);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        let b = VB_BLUR[0] * tmp[y * w + x];
        for (let d = 1; d <= r; d++) b += VB_BLUR[d] * (tmp[max(0, y - d) * w + x] + tmp[min(h - 1, y + d) * w + x]);
        const i = y * w + x;
        s[i] = t0[i] + VB_SHARPEN * (t0[i] - b);
      }
    }
    const light = vbPresent(t0, w, h);
    const inv = new Float64Array(n);
    for (let i = 0; i < n; i++) inv[i] = 1 - t0[i];
    const dark = vbPresent(inv, w, h);
    const lo = VB_FLOOR;
    const hi = 1 - VB_FLOOR;
    const b = VB_KNEE;
    const t = new Float64Array(n);
    for (let i = 0; i < n; i++) {
      const m = s[i] < 0.5 ? light[i] : dark[i];
      const c = min(1, max(0, s[i]));
      let y = lo + b * vbSoft((s[i] - lo) / b);
      y = hi - b * vbSoft((hi - y) / b);
      t[i] = (1 - m) * c + m * y;
    }
    return t;
  }

  // An integer hash of (x, y, pass) to 0..255, its top byte.
  function vbHash(x, y, pass) {
    let v = (imul(x, 374761393) + imul(y, 668265263) + imul(pass + 1, -2048144777)) | 0;
    v = imul(v ^ (v >>> 13), 1274126177);
    v ^= v >>> 16;
    return (v >>> 24) & 255;
  }

  function vonB(lum, w, h) {
    const n = w * h;
    const t = vbTarget(lum, w, h);
    const seed = new Float64Array(n);
    for (let i = 0; i < n; i++) seed[i] = 255 - 255 * t[i];
    const out = diffuse(seed, w, h, FLOYD, 16);
    // Near the ends only swaps: a lone dot in a light tint costs more than
    // the tint it carries, so toggles would clear it.
    const keep = new Uint8Array(n);
    for (let i = 0; i < n; i++) if (t[i] > 0 && t[i] < 1 && (t[i] < VB_CONSERVE || t[i] > 1 - VB_CONSERVE)) keep[i] = 1;
    // Each printer's error, filtered by VB_C: f1 for square dots, f2 for
    // gain. VB_C is the eye filter twice, so the error is filtered by it
    // twice, over the image and the eye's reach around it.
    const e1 = new Float64Array(n);
    const e2 = new Float64Array(n);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const i = y * w + x;
        e1[i] = out[i] - t[i];
        let k = 0;
        if (!out[i]) {
          if (x + 1 < w && out[i + 1]) k++;
          if (x > 0 && out[i - 1]) k++;
          if (y + 1 < h && out[i + w]) k++;
          if (y > 0 && out[i - w]) k++;
        }
        e2[i] = e1[i] + VB_GAIN * k;
      }
    }
    const E = VB_EYE;
    const es = 2 * E + 1;
    const H = VB_EYE_H;
    const pw = w + 2 * E;
    const ph = h + 2 * E;
    const m1 = new Float64Array(pw * ph);
    const m2 = new Float64Array(pw * ph);
    for (let y = 0; y < ph; y++) {
      const ky0 = y - 2 * E < 0 ? 2 * E - y : 0;
      const ky1 = y >= h ? h - 1 - y + 2 * E : 2 * E;
      for (let x = 0; x < pw; x++) {
        const kx0 = x - 2 * E < 0 ? 2 * E - x : 0;
        const kx1 = x >= w ? w - 1 - x + 2 * E : 2 * E;
        let a1 = 0;
        let a2 = 0;
        for (let ky = ky0; ky <= ky1; ky++) {
          const row = (y - 2 * E + ky) * w + x - 2 * E;
          const hrow = ky * es;
          for (let kx = kx0; kx <= kx1; kx++) {
            const c = H[hrow + kx];
            a1 += c * e1[row + kx];
            a2 += c * e2[row + kx];
          }
        }
        m1[y * pw + x] = a1;
        m2[y * pw + x] = a2;
      }
    }
    const f1 = new Float64Array(n);
    const f2 = new Float64Array(n);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        let a1 = 0;
        let a2 = 0;
        for (let ky = 0; ky < es; ky++) {
          const row = (y + ky) * pw + x;
          const hrow = ky * es;
          for (let kx = 0; kx < es; kx++) {
            const c = H[hrow + kx];
            a1 += c * m1[row + kx];
            a2 += c * m2[row + kx];
          }
        }
        f1[y * w + x] = a1 / VB_C0;
        f2[y * w + x] = a2 / VB_C0;
      }
    }
    // The footprint index of pixel i at (y, x): its white and black edge
    // neighbours, white × 5 + black.
    const mask = (i, y, x) => {
      let white = 0;
      let black = 0;
      if (x + 1 < w) {
        if (out[i + 1]) black++;
        else white |= 1;
      }
      if (x > 0) {
        if (out[i - 1]) black++;
        else white |= 2;
      }
      if (y + 1 < h) {
        if (out[i + w]) black++;
        else white |= 4;
      }
      if (y > 0) {
        if (out[i - w]) black++;
        else white |= 8;
      }
      return white * 5 + black;
    };
    // f2 at (qy, qx), plus a × VB_K[mp] centred on (py, px).
    const f2at = (qy, qx, a, py, px, kp) => {
      const dy = qy - py + VB_KR;
      const dx = qx - px + VB_KR;
      return f2[qy * w + qx] + a * kp[dy * VB_KS + dx];
    };
    // A footprint's sum over f2, f2 moved by a × kp at (py, px).
    const dot2 = (y, x, m, a, py, px, kp) => {
      const white = (m / 5) | 0;
      const black = m - 5 * white;
      let s = (1 - VB_GAIN * black) * f2at(y, x, a, py, px, kp);
      if (white & 1) s += VB_GAIN * f2at(y, x + 1, a, py, px, kp);
      if (white & 2) s += VB_GAIN * f2at(y, x - 1, a, py, px, kp);
      if (white & 4) s += VB_GAIN * f2at(y + 1, x, a, py, px, kp);
      if (white & 8) s += VB_GAIN * f2at(y - 1, x, a, py, px, kp);
      return s;
    };
    const stamp = (y, x, a, m) => {
      const k = VB_K[m];
      const y0 = max(0, y - VB_KR);
      const y1 = min(h - 1, y + VB_KR);
      const x0 = max(0, x - VB_KR);
      const x1 = min(w - 1, x + VB_KR);
      for (let qy = y0; qy <= y1; qy++) {
        const krow = (qy - y + VB_KR) * VB_KS - x + VB_KR;
        const row = qy * w;
        for (let qx = x0; qx <= x1; qx++) {
          f2[row + qx] += a * k[krow + qx];
          f1[row + qx] += a * VB_CK[krow + qx];
        }
      }
    };
    // Blocks of VB_B × VB_B dots. A block is searched again only if a dot
    // within the fields' reach of it changed in the pass before.
    const bw = ceil(w / VB_B);
    const bh = ceil(h / VB_B);
    let dirty = new Uint8Array(bw * bh).fill(1);
    let next = new Uint8Array(bw * bh);
    const reach = ceil((VB_KR + 2) / VB_B);
    const touch = (y, x) => {
      const by = (y / VB_B) | 0;
      const bx = (x / VB_B) | 0;
      for (let j = by - reach; j <= by + reach; j++) {
        if (j < 0 || j >= bh) continue;
        for (let k = bx - reach; k <= bx + reach; k++) if (k >= 0 && k < bw) next[j * bw + k] = 1;
      }
    };
    const k0 = VB_K[0];
    for (let pass = 0; pass < VB_ANNEAL + VB_PASSES; pass++) {
      const temp = pass < VB_ANNEAL ? VB_TEMP * (1 - pass / VB_ANNEAL) : 0;
      let changed = 0;
      for (let by = 0; by < bh; by++) {
        for (let bx = 0; bx < bw; bx++) {
          if (!dirty[by * bw + bx]) continue;
          const yEnd = min(h, by * VB_B + VB_B);
          const xEnd = min(w, bx * VB_B + VB_B);
          for (let y = by * VB_B; y < yEnd; y++) {
            for (let x = bx * VB_B; x < xEnd; x++) {
              const i = y * w + x;
              const a = out[i] ? -1 : 1;
              const mp = mask(i, y, x);
              const kp = VB_K[mp];
              const dp = VB_W1 * (2 * a * f1[i] + 1) + VB_W2 * (2 * a * dot2(y, x, mp, 0, y, x, k0) + VB_FCF[mp]);
              let best = keep[i] ? Infinity : dp;
              let sy = 0;
              let sx = 0;
              let swap = false;
              out[i] ^= 1;
              for (let dy = -1; dy <= 1; dy++) {
                const ry = y + dy;
                if (ry < 0 || ry >= h) continue;
                for (let dx = -1; dx <= 1; dx++) {
                  const rx = x + dx;
                  if ((dy === 0 && dx === 0) || rx < 0 || rx >= w) continue;
                  const j = ry * w + rx;
                  // out[i] is flipped here, so a dot of the other colour
                  // now matches it.
                  if (out[j] !== out[i]) continue;
                  const mr = mask(j, ry, rx);
                  const f1r = f1[j] + a * VB_C[(dy + VB_R) * VB_SIDE + dx + VB_R];
                  const d =
                    dp + VB_W1 * (-2 * a * f1r + 1) + VB_W2 * (-2 * a * dot2(ry, rx, mr, a, y, x, kp) + VB_FCF[mr]);
                  if (d < best) {
                    best = d;
                    sy = dy;
                    sx = dx;
                    swap = true;
                  }
                }
              }
              out[i] ^= 1;
              const bar = temp > 0 ? temp * ((vbHash(x, y, pass) + 0.5) / 128) : -1e-9;
              if (best < bar) {
                changed++;
                out[i] ^= 1;
                stamp(y, x, a, mp);
                touch(y, x);
                if (swap) {
                  const ry = y + sy;
                  const rx = x + sx;
                  const j = ry * w + rx;
                  const mr = mask(j, ry, rx);
                  out[j] ^= 1;
                  stamp(ry, rx, -a, mr);
                }
              }
            }
          }
        }
      }
      if (!changed && pass >= VB_ANNEAL) break;
      if (pass + 1 < VB_ANNEAL) {
        dirty.fill(1);
        next.fill(0);
      } else {
        const done = dirty;
        dirty = next;
        next = done.fill(0);
      }
    }
    return out;
  }

  // High contrast: the cheap scanner of a 1990s fax. An S-curve sends
  // everything below 64 to black and above 192 to white; only the midtones
  // between are left to dither. In place.
  function crush(lum) {
    for (let i = 0; i < lum.length; i++) {
      const t = Math.min(1, Math.max(0, (lum[i] - 64) / 128));
      lum[i] = 255 * t * t * (3 - 2 * t);
    }
  }

  function method1(lum, w, h, method) {
    switch (method) {
      case "dbs":
        return dbs(lum, w, h);
      case "floyd-steinberg":
        return diffuse(lum, w, h, FLOYD, 16);
      case "bayer":
        return threshold(lum, w, h, BAYER, 8);
      case "halftone":
        return threshold(lum, w, h, HALFTONE, 8);
      case "threshold":
        return cut(lum, w, h);
      case "von-b":
        return vonB(lum, w, h);
      default:
        return diffuse(lum, w, h, ATKINSON, 8);
    }
  }

  // lum: luminance 0..255 per pixel, row by row (float64). Returns one byte
  // per pixel, 1 for a black dot. Options, both off by default, apply in this
  // order: levels, contrast. They change lum in place.
  function dither(lum, w, h, method, options = {}) {
    if (options.levels) levels(lum);
    if (options.contrast) crush(lum);
    return method1(lum, w, h, method);
  }

  window.facsimileDither = { METHODS, LEGACY, dither, levels, crush, BAYER, HALFTONE, CPP };
})();
