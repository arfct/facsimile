// Draws a transmission for an Epson Server Direct Print machine with
// Cloudflare Browser Rendering, as the Pi draws one in headless Chromium
// (pi/facsimile_pi.py, Renderer.render): the renderer page at /render/,
// `window.facsimile.render(transmission, { dots, photos })` with photos as
// data URLs, a capture at one pixel per dot clipped to the size it returns,
// then a threshold at 128 (ios/ShareUI/Threshold.swift, Threshold.kt) and
// packing to 1-bit rows. The threshold and packing run in the page, on a
// canvas holding the capture, so the Worker needs no PNG decoder.
import puppeteer from "@cloudflare/puppeteer";
import { type Bitmap, rowBytes, unbase64 } from "./epson";
import type { Env } from "./store";

// The production renderer, the page the Pi loads.
export const RENDER_URL = "https://facsimile.fyi/render/";

export interface EpsonRenderer {
  // `transmission` is the poll JSON; `photos` are data URLs.
  render(env: Env, transmission: unknown, photos: string[], dots: number): Promise<Bitmap>;
}

// Scripts are passed to the page as strings, not functions: the Worker's
// bundle names functions with a helper (`__name`) the page does not have.
const READY = "document.readyState === 'complete' && !!window.facsimile";

// In the page: the capture (base64 PNG) drawn on white, each dot's luminance
// as PIL's `convert("L")` computes it, black below 128, packed MSB first.
// Returns the packed rows in base64.
const threshold = (png: string, width: number, height: number) => `(async () => {
  const img = new Image();
  img.src = "data:image/png;base64,${png}";
  await img.decode();
  const c = document.createElement("canvas");
  c.width = ${width}; c.height = ${height};
  const g = c.getContext("2d", { willReadFrequently: true });
  g.fillStyle = "#fff"; g.fillRect(0, 0, ${width}, ${height});
  g.imageSmoothingEnabled = false;
  g.drawImage(img, 0, 0, ${width}, ${height});
  const d = g.getImageData(0, 0, ${width}, ${height}).data;
  const rb = ${rowBytes(width)};
  const out = new Uint8Array(rb * ${height});
  for (let y = 0; y < ${height}; y++) {
    for (let x = 0; x < ${width}; x++) {
      const i = (y * ${width} + x) * 4;
      const l = (d[i] * 19595 + d[i + 1] * 38470 + d[i + 2] * 7471 + 0x8000) >> 16;
      if (l < 128) out[y * rb + (x >> 3)] |= 0x80 >> (x & 7);
    }
  }
  let s = "";
  for (let i = 0; i < out.length; i += 0x8000) s += String.fromCharCode(...out.subarray(i, i + 0x8000));
  return btoa(s);
})()`;

export const browserRenderer: EpsonRenderer = {
  async render(env, transmission, photos, dots) {
    if (!env.BROWSER) throw new Error("no BROWSER binding");
    const browser = await puppeteer.launch(env.BROWSER);
    try {
      const page = await browser.newPage();
      await page.setViewport({ width: dots, height: 64, deviceScaleFactor: 1 });
      await page.goto(RENDER_URL, { waitUntil: "load", timeout: 30000 });
      await page.waitForFunction(READY, { timeout: 30000 });
      const call = `window.facsimile.render(${JSON.stringify(transmission)}, ${JSON.stringify({ dots, photos })})`;
      const size = (await page.evaluate(call)) as { width?: unknown; height?: unknown } | null;
      const width = Math.round(Number(size?.width));
      const height = Math.round(Number(size?.height));
      if (!(width > 0 && height > 0)) throw new Error("render() returned no usable size");
      if (width !== dots) throw new Error(`render() returned width ${width}, not ${dots}`);
      await page.setViewport({ width, height, deviceScaleFactor: 1 });
      const shot = await page.screenshot({
        type: "png",
        encoding: "base64",
        captureBeyondViewport: true,
        clip: { x: 0, y: 0, width, height, scale: 1 },
      });
      const packed = (await page.evaluate(threshold(String(shot), width, height))) as string;
      const rows = unbase64(packed);
      if (rows.length !== rowBytes(width) * height) throw new Error("threshold returned the wrong size");
      return { width, height, rows };
    } finally {
      await browser.close();
    }
  },
};

// Tests replace `current` with a stub.
export const epsonRenderer: { current: EpsonRenderer } = { current: browserRenderer };
