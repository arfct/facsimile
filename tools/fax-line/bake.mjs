// Bake the iconic sounds the apps play, and print the dial check values.
//
//   node tools/fax-line/bake.mjs
//
// Writes ios/Facsimile/Sounds/fax-send.wav (the iconic send without its dial:
// the handshake, the flyby and the pop) and fax-receive.wav (the iconic
// receive), 48 kHz 16-bit stereo. Android bundles the same folder.
// fax_notify.wav is fax-receive.wav at a quarter of its level, the sound of
// the INCOMING FAX notification (APNs `sound`, the Android channel's sound):
// a notification plays at the system's level, so the quarter is baked in.
// Android resource names allow no dashes, hence the underscore. The apps
// make the dial on the phone (dialTones in fax.js, ported to
// ios/ShareUI/FaxDial.swift and android/.../FaxDial.kt), then wait
// ICONIC.dialPause less the 50 ms lead-in that fax-send.wav starts with.
// The printed values are what FaxDial's tests on both platforms expect.

import { writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { ICONIC, dialTones, renderIconic, wav } from "./fax.js";

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, "../../ios/Facsimile/Sounds");

for (const [name, opts] of [["fax-send", { scene: "send", dial: 0 }], ["fax-receive", { scene: "receive" }]]) {
  const r = renderIconic(opts);
  writeFileSync(join(out, `${name}.wav`), wav(r.channels, r.sampleRate));
  let peak = 0;
  for (const c of r.channels) for (const v of c) peak = Math.max(peak, Math.abs(v));
  console.log(`${name}.wav  ${r.duration.toFixed(3)} s  peak ${peak.toFixed(3)}`);
  if (name === "fax-receive") {
    const quiet = r.channels.map((c) => c.map((v) => v * 0.25));
    writeFileSync(join(out, "fax_notify.wav"), wav(quiet, r.sampleRate));
    console.log(`fax_notify.wav  ${r.duration.toFixed(3)} s  peak ${(peak * 0.25).toFixed(3)}`);
  }
}

console.log(`dial pause after the tones: ${Math.round((ICONIC.dialPause - 0.05) * 1000)} ms`);
for (const number of ["+1 415 555 0100", "(415) 555-0100"]) {
  const d = dialTones(number);
  let sum = 0;
  for (const v of d) sum += v * v;
  const at = [2400, 9000, 21000].map((i) => d[i].toFixed(6));
  console.log(`dial "${number}": ${d.length} samples, sum of squares ${sum.toFixed(4)}, samples 2400/9000/21000 ${at.join(" ")}`);
}
