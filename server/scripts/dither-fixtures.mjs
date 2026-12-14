#!/usr/bin/env node
// Checks public/render/dither.js against tools/dither-fixtures/dither.json, the
// luminance in and dots out that the apps' ports are tested against too.
// `--write` rewrites the file from dither.js; say so in the PR when it changes.
// Part of `npm run check`.
//
// Inputs are multiples of 1/4 so they survive JSON in every language exactly.
// Dots are packed eight to a byte, the first pixel in the high bit, each row
// padded to whole bytes, then hex.
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import vm from "node:vm";

const here = (p) => new URL(p, import.meta.url);
const window = {};
vm.runInNewContext(readFileSync(here("../public/render/dither.js"), "utf8"), { window, Math });
const D = window.facsimileDither;
const allow = JSON.parse(readFileSync(here("../src/allow.json"), "utf8"));
assert.deepEqual([...D.METHODS], allow.dither, "dither.js METHODS and allow.json dither differ");

// A seeded generator, so the inputs never change.
function lcg(seed) {
  let s = seed >>> 0;
  return () => {
    s = (Math.imul(s, 1664525) + 1013904223) >>> 0;
    return s / 4294967296;
  };
}

function inputs() {
  const out = [];
  // A ramp, white to black, left to right.
  {
    const w = 64;
    const h = 24;
    const lum = [];
    for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) lum.push(Math.round(((w - 1 - x) / (w - 1)) * 1020) / 4);
    out.push({ name: "ramp", width: w, height: h, lum });
  }
  // A dim, low-contrast disc on noise: what levels are for.
  {
    const w = 48;
    const h = 40;
    const r = lcg(7);
    const lum = [];
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const d = Math.hypot(x - 24, y - 20);
        const base = d < 12 ? 70 : 120;
        lum.push(Math.round((base + r() * 40) * 4) / 4);
      }
    }
    out.push({ name: "dim-disc", width: w, height: h, lum });
  }
  // Edges and detail: a checkerboard of 3-pixel squares over a vertical ramp.
  {
    const w = 37;
    const h = 29;
    const lum = [];
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const check = (Math.floor(x / 3) + Math.floor(y / 3)) % 2 ? 40 : 0;
        lum.push(Math.min(255, Math.round((y / (h - 1)) * 215 * 4) / 4 + check));
      }
    }
    out.push({ name: "checks", width: w, height: h, lum });
  }
  return out;
}

function pack(dots, w, h) {
  const row = Math.ceil(w / 8);
  const bytes = new Uint8Array(row * h);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) if (dots[y * w + x]) bytes[y * row + (x >> 3)] |= 0x80 >> (x & 7);
  }
  return Buffer.from(bytes).toString("hex");
}

// Each method with no options, each option alone, and all three.
const OPTIONS = [
  { levels: false, contrast: false, standard: false },
  { levels: true, contrast: false, standard: false },
  { levels: false, contrast: true, standard: false },
  { levels: false, contrast: false, standard: true },
  { levels: true, contrast: true, standard: true },
];
const name = (r) => [r.method, ...["levels", "contrast", "standard"].filter((k) => r[k])].join(" ");

const cases = [];
for (const input of inputs()) {
  const results = [];
  for (const method of D.METHODS) {
    for (const options of OPTIONS) {
      const lum = Float64Array.from(input.lum);
      const dots = D.dither(lum, input.width, input.height, method, options);
      results.push({ method, ...options, dots: pack(dots, input.width, input.height) });
    }
  }
  cases.push({ ...input, results });
}
const file = here("../../tools/dither-fixtures/dither.json");
const text = `${JSON.stringify({ cases })}\n`;
if (process.argv.includes("--write")) {
  writeFileSync(file, text);
  console.log(`dither: wrote ${cases.length * D.METHODS.length * OPTIONS.length} fixtures`);
} else {
  const want = JSON.parse(readFileSync(file, "utf8"));
  assert.equal(want.cases.length, cases.length, "case count");
  for (const [i, c] of want.cases.entries()) {
    assert.equal(c.results.length, cases[i].results.length, `${c.name}: result count`);
    for (const [j, r] of c.results.entries()) {
      assert.equal(cases[i].results[j].dots, r.dots, `${c.name}: ${name(r)}`);
    }
  }
  console.log(`dither: ${cases.length * D.METHODS.length * OPTIONS.length} fixtures match`);
}
