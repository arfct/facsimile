import { chromium, webkit } from "playwright";
import { writeFileSync } from "node:fs";
const rows = [[7,400,"TO FROM RE URGENT 0123456789"],[10,700,"TO FROM RE URGENT 0123456789"],[10,400,"READ AND KEEP NO REPLY NEEDED"],[13,400,"Saturday, 7pm. Bring the good olive oil."],[15,700,"END OF COVER S5 B8 O0 Il1"],[20,400,"MARGOT 12 DEC 2026"],[10.5,400,"Half sizes 10.5"],[12.75,400,"Odd head 12.75"]];
const res = {};
for (const [name, type, dsf] of [["chromium", chromium, 1], ["webkit", webkit, 1], ["webkit", webkit, 3], ["chromium", chromium, 3]]) {
  const b = await type.launch(); const ctx = await b.newContext({ viewport: { width: 384, height: 300 }, deviceScaleFactor: dsf });
  const p = await ctx.newPage(); await p.goto("file://" + process.cwd() + "/vf.html");
  res[`${name}-dsf${dsf}`] = await p.evaluate((r) => go(r), rows);
  await p.screenshot({ path: `cur/vf-${name}-dsf${dsf}.png` }); await b.close();
}
writeFileSync("cur/vf.json", JSON.stringify({ rows, res }));
