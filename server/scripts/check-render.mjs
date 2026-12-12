// Checks the renderer's address formatting without a browser: loads
// public/render/render.js in a bare VM context and calls
// window.facsimile.formatNumber. Part of `npm run check`.
//
// A long email address must come out at most 24 characters, which keeps it
// inside the FAX NO. field and lets the TTI line fit 384 dots even with a
// 32-character name of W's (measured in Chrome at 191, 384 and 576 dots).
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const src = readFileSync(new URL("../public/render/render.js", import.meta.url), "utf8");
const window = {
  facsimileBundle: {
    allow: { elements: [], dropWithContent: [], classes: [], namePattern: "^$", photoPattern: "^$" },
    forms: {},
  },
};
vm.runInNewContext(src, {
  window,
  location: { search: "" },
  URLSearchParams,
  Map,
  Set,
  RegExp,
  Math,
  Number,
  String,
  Array,
  JSON,
  Date,
});
const format = window.facsimile.formatNumber;

const cases = [
  ["+15105550142", "+1 510 555 0142"],
  ["+151****0142", "+151****0142"],
  ["+447700900123", "+447700900123"],
  ["m***@example.com", "M***@EXAMPLE.COM"],
  ["margot@example.com", "MARGOT@EXAMPLE.COM"],
  ["m***@verylongdepartmentname.engineering.example-university.co.uk", "M***@VERY...ERSITY.CO.UK"],
  [`${"x".repeat(64)}@${"y".repeat(60)}.example.com`, "XXXXXXXXX....EXAMPLE.COM"],
  [undefined, ""],
];
for (const [input, want] of cases) assert.equal(format(input), want, `formatNumber(${input})`);
for (let n = 1; n <= 254; n++) {
  const a = `${"a".repeat(Math.max(1, n - 12))}@example.com`;
  assert.ok(Array.from(format(a)).length <= 24, `${a.length}-character address`);
}
console.log(`render: ${cases.length + 254} address checks passed`);
