// Renders every form sample through the renderer, per engine and head, and
// records the position of every character set in FxTerm.
//   node render.mjs <public dir> <out dir>
import { chromium, webkit } from "playwright";
import { mkdirSync, writeFileSync } from "node:fs";

const [pub, out] = process.argv.slice(2);
const index = `file://${pub}/render/index.html`;
const HEADS = [192, 360, 384, 512, 576];
// webkit3-ios: WebKit at 3x with smoothing forced on, as iOS ignores
// -webkit-font-smoothing; reduced 3x3 like Threshold.bitmap afterwards.
const RUNS = [
  ["chromium1", chromium, 1, false],
  ["webkit1", webkit, 1, false],
  ["webkit3", webkit, 3, false],
  ["webkit3-ios", webkit, 3, true],
];
const forms = [
  "standard", "addressed", "stamp", "banner", "urgent", "light", "count",
  "inverse", "attention", "poster", "routing", "phone", "plain",
];
const probe = () => {
  const recs = [];
  const range = document.createRange();
  const walk = document.createTreeWalker(document.getElementById("sheet"), NodeFilter.SHOW_TEXT);
  for (let n = walk.nextNode(); n; n = walk.nextNode()) {
    const el = n.parentElement;
    const cs = getComputedStyle(el);
    const m = /FxTerm (\d+)/.exec(cs.fontFamily);
    if (!m) continue;
    const up = cs.textTransform === "uppercase";
    const white = /255,\s*255,\s*255/.test(cs.color);
    for (let i = 0; i < n.data.length; i++) {
      const ch = n.data[i];
      if (!ch.trim()) continue;
      range.setStart(n, i);
      range.setEnd(n, i + 1);
      const r = range.getClientRects()[0];
      if (!r) continue;
      recs.push({
        c: up ? ch.toUpperCase() : ch, x: r.left, y: r.top, px: Number(m[1]),
        size: Number.parseFloat(cs.fontSize), bold: Number.parseInt(cs.fontWeight, 10) >= 600, white,
        cls: el.className || el.tagName,
      });
    }
  }
  return recs;
};
for (const [name, type, dsf, aa] of RUNS) {
  const browser = await type.launch();
  mkdirSync(`${out}/${name}`, { recursive: true });
  const meta = {};
  for (const dots of HEADS) {
    for (const form of forms) {
      const ctx = await browser.newContext({ viewport: { width: dots, height: 800 }, deviceScaleFactor: dsf, bypassCSP: true });
      const page = await ctx.newPage();
      await page.goto(`${index}?sample=${form}&dots=${dots}`);
      await page.waitForFunction(() => document.documentElement.hasAttribute("data-rendered") || document.documentElement.hasAttribute("data-error"));
      const err = await page.evaluate(() => document.documentElement.getAttribute("data-error"));
      if (err) throw new Error(`${name} ${dots} ${form}: ${err}`);
      if (aa) await page.addStyleTag({ content: "#sheet, #sheet * { -webkit-font-smoothing: auto !important; }" });
      const res = await page.evaluate(() => window.facsimile.last.result);
      await page.setViewportSize({ width: res.width, height: res.height });
      await page.waitForTimeout(50);
      await page.screenshot({ path: `${out}/${name}/${dots}-${form}.png`, fullPage: true });
      const info = await page.evaluate(() => ({ pixel: window.facsimile.last.pixel, tti: window.facsimile.last.tti }));
      meta[`${dots}-${form}`] = { ...res, ...info, chars: await page.evaluate(probe) };
      await ctx.close();
    }
  }
  writeFileSync(`${out}/${name}/meta.json`, JSON.stringify(meta));
  await browser.close();
  console.log(name, "done");
}
