// Render the two scenes to WAV, then check that the T.30 frames decode.
//
//   node tools/fax-line/render.mjs [outDir]
//
// Writes send.wav and receive.wav (16 kHz mono, realistic defaults) and prints
// each V.21 segment's decoded frames with their FCS check.

import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { fcs, render, wav } from "./fax.js";

const here = dirname(fileURLToPath(import.meta.url));
const outDir = process.argv[2] || join(here, "out");
mkdirSync(outDir, { recursive: true });

/** Non-coherent V.21 channel 2 demodulator, clocked from the segment start. */
function demodV21(x, sr, t0, t1) {
  const bits = [];
  const n = Math.round(sr / 300);
  for (let t = t0; t + 1 / 300 <= t1; t += 1 / 300) {
    const i0 = Math.round(t * sr);
    const e = (hz) => {
      let re = 0, im = 0;
      for (let i = 0; i < n; i++) {
        const w = (2 * Math.PI * hz * i) / sr;
        re += x[i0 + i] * Math.cos(w);
        im += x[i0 + i] * Math.sin(w);
      }
      return re * re + im * im;
    };
    bits.push(e(1650) > e(1850) ? 1 : 0);
  }
  return bits;
}

/** Split an HDLC bitstream on flags, remove stuffed zeros, return frames as bytes. */
function deframe(bits) {
  const frames = [];
  let cur = null;
  let ones = 0;
  for (let i = 0; i < bits.length; i++) {
    if (bits.slice(i, i + 8).join("") === "01111110") {
      if (cur && cur.length >= 32) frames.push(cur);
      cur = [];
      i += 7;
      ones = 0;
      continue;
    }
    if (!cur) continue;
    const b = bits[i];
    if (ones === 5 && b === 0) {
      ones = 0;
      continue;
    }
    ones = b ? ones + 1 : 0;
    cur.push(b);
  }
  return frames.map((f) => {
    const bytes = [];
    for (let i = 0; i + 8 <= f.length; i += 8) {
      let v = 0;
      for (let k = 0; k < 8; k++) v |= f[i + k] << k;
      bytes.push(v);
    }
    return bytes;
  });
}

const NAMES = { 0x20: "NSF", 0x40: "CSI", 0x80: "DIS", 0x43: "TSI", 0x83: "DCS", 0x84: "CFR", 0x8c: "MCF", 0x2f: "EOP", 0xfb: "DCN" };

let failures = 0;
for (const scene of ["send", "receive"]) {
  const r = render({ scene, sampleRate: 16000 });
  writeFileSync(join(outDir, `${scene}.wav`), wav(r.samples, r.sampleRate));
  console.log(`${scene}.wav  ${r.duration.toFixed(2)} s`);
  for (const s of r.segments) {
    let line = `  ${s.t0.toFixed(3).padStart(7)}  ${s.t1.toFixed(3).padStart(7)}  ${s.side.padEnd(6)}  ${s.label}`;
    if (s.kind === "v21") {
      const frames = deframe(demodV21(r.samples, r.sampleRate, s.t0, s.t1));
      const got = frames.map((f) => {
        const body = f.slice(0, -2);
        const ok = fcs(body).join() === f.slice(-2).join();
        if (!ok) failures++;
        const name = NAMES[body[2]] || body[2]?.toString(16);
        const id = name === "CSI" || name === "TSI" ? `"${String.fromCharCode(...body.slice(3).reverse()).trim()}"` : "";
        return `${name}${id ? ` ${id}` : ""} ${ok ? "FCS ok" : "FCS BAD"}`;
      });
      line += `  ->  ${got.join(", ")}`;
    }
    console.log(line);
  }
}
if (failures) {
  console.error(`${failures} frame(s) failed the FCS check`);
  process.exit(1);
}
