// Renders every form sample through the renderer, per engine and head, and
// records the pen position of every character set in Integer Flex or Integer
// Flex Compact.
//   node render.mjs <public dir> <out dir> [runs] [heads]
// runs: comma list of chromium1, webkit1, webkit3, webkit3-ios (default all)
// heads: comma list of dots (default 192,360,384,512,576)
import { chromium, webkit } from "playwright";
import { mkdirSync, writeFileSync } from "node:fs";

const [pub, out, runArg, headArg] = process.argv.slice(2);
const index = `file://${pub}/render/index.html`;
const HEADS = headArg ? headArg.split(",").map(Number) : [192, 360, 384, 512, 576];
// webkit3-ios: WebKit at 3x with smoothing forced on, as iOS ignores
// -webkit-font-smoothing; reduced 3x3 like Threshold.bitmap afterwards.
const ALL = [
  ["chromium1", chromium, 1, false],
  ["webkit1", webkit, 1, false],
  ["webkit3", webkit, 3, false],
  ["webkit3-ios", webkit, 3, true],
];
const RUNS = runArg ? ALL.filter((r) => runArg.split(",").includes(r[0])) : ALL;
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
    const m = /Integer Flex( Compact)?/.exec(cs.fontFamily.split(",")[0]);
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
        c: up ? ch.toUpperCase() : ch, x: r.left, y: r.top, h: r.height, w: r.width,
        family: m[1] ? "flex-compact" : "flex",
        size: Number.parseFloat(cs.fontSize), weight: Number.parseInt(cs.fontWeight, 10), white,
        cls: typeof el.className === "string" && el.className ? el.className : el.tagName,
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
      const info = await page.evaluate(() => ({ pixel: window.facsimile.last.pixel ?? null, tti: window.facsimile.last.tti ?? null }));
      meta[`${dots}-${form}`] = { ...res, ...info, chars: await page.evaluate(probe) };
      await ctx.close();
    }
  }
  writeFileSync(`${out}/${name}/meta.json`, JSON.stringify(meta));
  await browser.close();
  console.log(name, "done");
}
