// Checks the renderer's address and link formatting without a browser: loads
// public/render/render.js in a bare VM context and calls
// window.facsimile.formatNumber and formatLink, and encodes the links with the
// vendored public/render/qrcodegen.js. Part of `npm run check`.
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
  encodeURIComponent,
});
const format = window.facsimile.formatNumber;

const cases = [
  ["+15105550142", "+1 510 555 0142"],
  ["+151****0142", "+151****0142"],
  ["+445550100123", "+445550100123"],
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

// The sender's link (docs/plans/2026-12-12-deep-links.md, "The format").
const link = window.facsimile.formatLink;
const links = [
  [["7K3M9QXA2F", "Margot"], "HTTPS://FACSIMILE.FYI/TO/7K3M9QXA2F/MARGOT"],
  [["7k3m9qxa2f", "margot"], "HTTPS://FACSIMILE.FYI/TO/7K3M9QXA2F/MARGOT"],
  [["7K3M9QXA2F", "Margot and Nicholas"], "HTTPS://FACSIMILE.FYI/TO/7K3M9QXA2F/MARGOT%20AND%20NICHOLAS"],
  [["7K3M9QXA2F", "Inès"], "HTTPS://FACSIMILE.FYI/TO/7K3M9QXA2F/IN%C3%88S"],
  [["7K3M9QXA2F", "O'Neil (home)!"], "HTTPS://FACSIMILE.FYI/TO/7K3M9QXA2F/O%27NEIL%20%28HOME%29%21"],
  [["7K3M9QXA2F", ""], "HTTPS://FACSIMILE.FYI/TO/7K3M9QXA2F"],
  [["7K3M9QXA2F", undefined], "HTTPS://FACSIMILE.FYI/TO/7K3M9QXA2F"],
  [["W".repeat(10), "W".repeat(40)], `HTTPS://FACSIMILE.FYI/TO/${"W".repeat(10)}/${"W".repeat(32)}`],
  [[undefined, "Margot"], ""],
  [["7K3M9QXA2", "Margot"], ""],
  [["7K3M9QXA2FF", "Margot"], ""],
  [["7K3M9QXA2U", "Margot"], ""],
  [["7K3M9QXA/F", "Margot"], ""],
];
for (const [[h, n], want] of links) assert.equal(link(h, n), want, `formatLink(${h}, ${n})`);

// Sizes in the plan: 42 characters is version 3, a 32-character name version 4.
const qrwin = {};
vm.runInNewContext(readFileSync(new URL("../public/render/qrcodegen.js", import.meta.url), "utf8"), qrwin);
const { QrCode, QrSegment } = vm.runInNewContext("qrcodegen", qrwin);
const encode = (text) => {
  const segs = QrSegment.makeSegments(text);
  const code = QrCode.encodeSegments(segs, QrCode.Ecc.MEDIUM, 1, 40, -1, false);
  return { version: code.version, alphanumeric: segs.length === 1 && segs[0].mode === QrSegment.Mode.ALPHANUMERIC };
};
assert.deepEqual(encode(link("7K3M9QXA2F", "Margot")), { version: 3, alphanumeric: true });
assert.deepEqual(encode(link("7K3M9QXA2F", "M".repeat(32))), { version: 4, alphanumeric: true });
assert.deepEqual(encode(link("7K3M9QXA2F", "Margot and Bartholomew Featherstone")), { version: 4, alphanumeric: true });
console.log(`render: ${links.length + 3} link checks passed`);
