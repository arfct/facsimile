// Runs the PRODUCTION dither methods (server/public/render/dither.js, loaded
// unmodified into a vm context with a fake window) over a directory of 8-bit
// grayscale images given as raw .gray files with a sidecar size, and writes
// raw dots back. Python does the PNG decoding/encoding (no npm deps here).
//
//   node tools/dither-eval/baselines.mjs METHOD IN_DIR OUT_DIR
//
// IN_DIR holds NAME.gray (w*h bytes, 255 = white) and NAME.json {w, h}.
// OUT_DIR gets NAME.gray (w*h bytes, 0 = black dot, 255 = white) and
// timings.json {NAME: ms}.
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const src = fs.readFileSync(path.join(here, "../../server/public/render/dither.js"), "utf8");
const ctx = { window: {} };
vm.runInNewContext(src, ctx);
const D = ctx.window.facsimileDither;

const [method, inDir, outDir] = process.argv.slice(2);
if (!D.METHODS.includes(method)) throw new Error(`unknown method ${method}`);
fs.mkdirSync(outDir, { recursive: true });
const timings = {};
for (const f of fs.readdirSync(inDir).filter((f) => f.endsWith(".gray")).sort()) {
  const name = f.slice(0, -5);
  const { w, h } = JSON.parse(fs.readFileSync(path.join(inDir, `${name}.json`), "utf8"));
  const bytes = fs.readFileSync(path.join(inDir, f));
  const lum = new Float64Array(w * h);
  for (let i = 0; i < w * h; i++) lum[i] = bytes[i];
  const t0 = performance.now();
  const dots = D.dither(lum, w, h, method, {});
  timings[name] = performance.now() - t0;
  const out = Buffer.alloc(w * h);
  for (let i = 0; i < w * h; i++) out[i] = dots[i] ? 0 : 255;
  fs.writeFileSync(path.join(outDir, `${name}.gray`), out);
}
fs.writeFileSync(path.join(outDir, "timings.json"), JSON.stringify(timings));
