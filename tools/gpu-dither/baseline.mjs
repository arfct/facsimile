// Runs the repo's reference dither (server/public/render/dither.js) on raw
// luminance, so the comparison uses the shipped code and not a port of it.
//
//   node baseline.mjs METHOD W H < lum.u8 > dots.u8
//
// stdin: W*H bytes of luminance. stdout: W*H bytes, 1 = black dot.
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const src = readFileSync(join(here, "../../server/public/render/dither.js"), "utf8");
const window = {};
vm.runInNewContext(src, { window });

const [method, w, h] = [process.argv[2], +process.argv[3], +process.argv[4]];
const bytes = readFileSync(0);
if (bytes.length !== w * h) throw new Error(`expected ${w * h} bytes, got ${bytes.length}`);
const lum = Float64Array.from(bytes);
const t0 = performance.now();
const out = window.facsimileDither.dither(lum, w, h, method);
process.stderr.write(`${method} ${w}x${h} ${(performance.now() - t0).toFixed(0)} ms\n`);
process.stdout.write(Buffer.from(out));
