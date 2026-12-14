// Photo dithering for the renderer: a photo's luminance to 1-bit dots, by one
// of five methods, with optional auto levels. A classic script, so it loads
// from a file:// URL in the apps' web views; it sets window.facsimileDither.
//
// The apps port this file for the FAX sheet's preview (ios/ShareUI/Dither.swift,
// android/.../Dither.kt). Given the same luminance the ports must give the same
// dots, so every step is plain float64 arithmetic in a fixed order, levels use
// an integer histogram, the halftone screen is ranked by integer keys, and the
// eye filter in DBS is rounded to six decimals so no platform's exp() can
// disagree. tools/dither-fixtures holds luminance in and dots out; `npm run
// check` and the apps' unit tests compare against it. Rewrite the fixtures with
// `node scripts/dither-fixtures.mjs --write` and say so in the PR. The photo
// itself is scaled by each platform's own drawing code, so a preview and the
// print can differ by a dot here and there.
//
// docs/plans/2026-12-13-photo-dithering.md has the methods and the reasons.
(() => {
  // The order the FAX sheet's preview swipes through; the first is the
  // default. src/allow.json lists the same names for the sanitisers.
  const METHODS = ["dbs", "floyd-steinberg", "atkinson", "bayer", "halftone"];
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

  // High contrast: the cheap scanner of a 1990s fax. An S-curve sends
  // everything below 64 to black and above 192 to white; only the midtones
  // between are left to dither. In place.
  function crush(lum) {
    for (let i = 0; i < lum.length; i++) {
      const t = Math.min(1, Math.max(0, (lum[i] - 64) / 128));
      lum[i] = 255 * t * t * (3 - 2 * t);
    }
  }

  // Standard mode: Group 3's 98 lines per inch, half the 196 of fine mode and
  // of a 203 dpi head. Each pair of rows is averaged, dithered as one, and
  // printed twice. An odd last row stands alone.
  function halveRows(lum, w, h) {
    const hh = Math.ceil(h / 2);
    const out = new Float64Array(w * hh);
    for (let y = 0; y < hh; y++) {
      const a = 2 * y * w;
      const b = 2 * y + 1 < h ? a + w : a;
      for (let x = 0; x < w; x++) out[y * w + x] = (lum[a + x] + lum[b + x]) / 2;
    }
    return out;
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
      default:
        return diffuse(lum, w, h, ATKINSON, 8);
    }
  }

  // lum: luminance 0..255 per pixel, row by row (float64). Returns one byte
  // per pixel, 1 for a black dot. Options, all off by default, apply in this
  // order: levels, contrast, standard. Levels and contrast change lum in place.
  function dither(lum, w, h, method, options = {}) {
    if (options.levels) levels(lum);
    if (options.contrast) crush(lum);
    if (!options.standard) return method1(lum, w, h, method);
    const half = method1(halveRows(lum, w, h), w, Math.ceil(h / 2), method);
    const out = new Uint8Array(w * h);
    for (let y = 0; y < h; y++) out.set(half.subarray((y >> 1) * w, ((y >> 1) + 1) * w), y * w);
    return out;
  }

  window.facsimileDither = { METHODS, LEGACY, dither, levels, crush, BAYER, HALFTONE, CPP };
})();
