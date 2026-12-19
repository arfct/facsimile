import { chromium, webkit } from "playwright";
const out = {};
for (const [name, type, dsf] of [["chromium", chromium, 1], ["webkit", webkit, 1], ["webkit", webkit, 3]]) {
  const b = await type.launch();
  for (const dots of [192, 360, 384, 512, 576]) {
    const ctx = await b.newContext({ viewport: { width: dots, height: 600 }, deviceScaleFactor: dsf });
    const p = await ctx.newPage(); await p.goto("file://" + process.cwd() + "/sample.html");
    const r = await p.evaluate((d) => go(d), dots);
    await p.setViewportSize({ width: dots, height: Math.ceil(r.h) });
    await p.screenshot({ path: `cur/sample-${name}-dsf${dsf}-${dots}.png` });
    out[`${name}-dsf${dsf}-${dots}`] = r; await ctx.close();
  }
  await b.close();
}
console.log(JSON.stringify(out));
