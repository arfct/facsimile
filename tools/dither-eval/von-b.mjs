// Von B as the renderer ships it: server/public/render/dither.js, loaded
// unmodified into a vm context with a fake window, run over a directory of
// photos. A method command for run.sh.
//
//   node tools/dither-eval/von-b.mjs --batch IN_DIR OUT_DIR
//
// IN_DIR: 8-bit grey PNGs, 255 = white. OUT_DIR gets the same names, 0 = a
// black dot. PNG is read and written with node:zlib alone: 8-bit grey or
// RGB(A), non-interlaced, as the harness writes them.
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const src = fs.readFileSync(path.join(here, "../../server/public/render/dither.js"), "utf8");
const ctx = { window: {} };
vm.runInNewContext(src, ctx);
const D = ctx.window.facsimileDither;

function readPng(file) {
  const b = fs.readFileSync(file);
  let o = 8;
  let w = 0;
  let h = 0;
  let depth = 0;
  let type = 0;
  let interlace = 0;
  const idat = [];
  while (o < b.length) {
    const len = b.readUInt32BE(o);
    const kind = b.toString("ascii", o + 4, o + 8);
    const data = b.subarray(o + 8, o + 8 + len);
    if (kind === "IHDR") {
      w = data.readUInt32BE(0);
      h = data.readUInt32BE(4);
      depth = data[8];
      type = data[9];
      interlace = data[12];
    } else if (kind === "IDAT") idat.push(data);
    o += 12 + len;
  }
  const ch = { 0: 1, 2: 3, 4: 2, 6: 4 }[type];
  if (depth !== 8 || !ch || interlace) throw new Error(`${file}: unsupported PNG (depth ${depth}, type ${type})`);
  const raw = zlib.inflateSync(Buffer.concat(idat));
  const stride = w * ch;
  const px = Buffer.alloc(stride * h);
  const prev = Buffer.alloc(stride);
  for (let y = 0; y < h; y++) {
    const f = raw[y * (stride + 1)];
    const line = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    const cur = px.subarray(y * stride, (y + 1) * stride);
    const up = y ? px.subarray((y - 1) * stride, y * stride) : prev;
    for (let i = 0; i < stride; i++) {
      const a = i >= ch ? cur[i - ch] : 0;
      const c = i >= ch ? up[i - ch] : 0;
      let v = line[i];
      if (f === 1) v += a;
      else if (f === 2) v += up[i];
      else if (f === 3) v += (a + up[i]) >> 1;
      else if (f === 4) {
        const p = a + up[i] - c;
        const pa = Math.abs(p - a);
        const pb = Math.abs(p - up[i]);
        const pc = Math.abs(p - c);
        v += pa <= pb && pa <= pc ? a : pb <= pc ? up[i] : c;
      }
      cur[i] = v & 255;
    }
  }
  const lum = new Float64Array(w * h);
  for (let i = 0; i < w * h; i++) {
    if (ch < 3) lum[i] = px[i * ch];
    else lum[i] = Math.round(0.299 * px[i * ch] + 0.587 * px[i * ch + 1] + 0.114 * px[i * ch + 2]);
  }
  return { w, h, lum };
}

const crcTable = new Int32Array(256).map((_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c;
});
function chunk(kind, data) {
  const head = Buffer.alloc(8);
  head.writeUInt32BE(data.length, 0);
  head.write(kind, 4, "ascii");
  let c = -1;
  for (const byte of Buffer.concat([head.subarray(4), data])) c = crcTable[(c ^ byte) & 255] ^ (c >>> 8);
  const tail = Buffer.alloc(4);
  tail.writeUInt32BE((c ^ -1) >>> 0, 0);
  return Buffer.concat([head, data, tail]);
}
function writePng(file, w, h, grey) {
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(w, 0);
  ihdr.writeUInt32BE(h, 4);
  ihdr[8] = 8;
  const raw = Buffer.alloc((w + 1) * h);
  for (let y = 0; y < h; y++) grey.copy(raw, y * (w + 1) + 1, y * w, (y + 1) * w);
  const sig = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
  fs.writeFileSync(file, Buffer.concat([sig, chunk("IHDR", ihdr), chunk("IDAT", zlib.deflateSync(raw)), chunk("IEND", Buffer.alloc(0))]));
}

const args = process.argv.slice(2);
if (args[0] !== "--batch" || args.length !== 3) {
  process.stderr.write("usage: node tools/dither-eval/von-b.mjs --batch IN_DIR OUT_DIR\n");
  process.exit(2);
}
const [, inDir, outDir] = args;
fs.mkdirSync(outDir, { recursive: true });
for (const f of fs.readdirSync(inDir).filter((f) => f.toLowerCase().endsWith(".png")).sort()) {
  const { w, h, lum } = readPng(path.join(inDir, f));
  const t0 = performance.now();
  const dots = D.dither(lum, w, h, "von-b", {});
  const ms = performance.now() - t0;
  const out = Buffer.alloc(w * h);
  for (let i = 0; i < w * h; i++) out[i] = dots[i] ? 0 : 255;
  writePng(path.join(outDir, f), w, h, out);
  process.stderr.write(`von-b ${f} ${w}x${h} ${ms.toFixed(0)} ms\n`);
}
