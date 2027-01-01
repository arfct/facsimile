// Checks the renderer. Part of `npm run check`.
//
// Its address and link formatting without a browser: loads
// public/render/render.js in a bare VM context and calls
// window.facsimile.formatNumber and formatLink, and encodes the links with the
// vendored public/render/qrcodegen.js. Then attached faxes, drawn from file://
// in a headless Chrome (scripts/browser.mjs); with no Chrome that part is
// skipped, and says so.
//
// A long email address must come out at most 24 characters, which keeps it
// inside the FAX NO. field and lets the TTI line fit 384 dots even with a
// 32-character name of W's (measured in Chrome at 191, 384 and 576 dots).
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";
import { findChrome, withPage } from "./browser.mjs";

const src = readFileSync(new URL("../public/render/render.js", import.meta.url), "utf8");
const window = {
  facsimileBundle: {
    allow: { elements: [], dropWithContent: [], classes: [], namePattern: "^$", photoPattern: "^$", attached: {} },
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

// Attached faxes (docs/plans/2026-12-29-forward-and-resend.md).
const margot = { name: "MARGOT", number: "+151****0188", handle: "7K3M9QXA2F" };
const nicholas = { name: "NICHOLAS", number: "+141****0142", handle: "9QXA27K3MF" };
const ines = { name: "INES", number: "+121****0107", handle: "4QP7ZX2M9K" };
const original = { from: margot, to: nicholas, date: "2026-12-12T17:14:00Z", ref: "FX-000218" };
const current = { from: nicholas, to: ines, date: "2026-12-29T18:30:00Z", ref: "FX-000304" };
const FALLBACK = "<p data-fallback>FORWARDED FAX. FROM MARGOT, 12 DEC 2026 09:14, FX-000218.</p>";
const attach = (t, attrs, content, kind = "forward") =>
  `<article data-attached="${kind}" ${attrs} data-from="${t.from.name}" data-from-number="${t.from.number}" ` +
  `data-from-handle="${t.from.handle}" data-to="${t.to.name}" data-to-number="${t.to.number}" ` +
  `data-date="${t.date}" data-ref="${t.ref}">${FALLBACK}${content}</article>`;
const NONE = "<article></article>";
const COVER = '<article data-form="standard"><h1>Dinner</h1><p>You should come too.</p></article>';

async function checkAttached({ evaluate, shoot }) {
  // Two photos that dither differently: the cover's and the original's.
  const photos = await evaluate(`["#fff", "#777"].map((end) => {
    const c = document.createElement("canvas");
    c.width = 64; c.height = 40;
    const x = c.getContext("2d");
    const g = x.createLinearGradient(0, 0, 64, 40);
    g.addColorStop(0, "#000"); g.addColorStop(1, end);
    x.fillStyle = g; x.fillRect(0, 0, 64, 40);
    return c.toDataURL("image/png");
  })`);
  // Draws `t` and says what each sheet is: its form, where it is and its text.
  const draw = async (t, dots, urls = []) => {
    const size = await evaluate(`facsimile.render(${JSON.stringify(t)}, ${JSON.stringify({ dots, photos: urls })})`);
    const sheets = await evaluate(`Array.from(document.querySelectorAll("#sheet"), (s) => {
      const r = s.getBoundingClientRect();
      return { form: s.dataset.form, top: r.top, rows: r.height, text: s.innerText.replace(/\\s+/g, " ").trim() };
    })`);
    return { ...size, sheets };
  };
  const alone = async (t, dots, urls) => shoot(await draw(t, dots, urls));
  const part = (d, n) => shoot({ width: d.width, height: d.height, top: d.sheets[n].top, rows: d.sheets[n].rows });
  let checks = 0;
  const equal = (a, b, what) => {
    assert.deepEqual(a, b, what);
    checks += 1;
  };

  // The original comes out dot for dot as it does alone: every form, and none,
  // with its number, its QR code and its photo under another number.
  const forms = await evaluate("Object.keys(facsimileBundle.forms).filter((f) => !f.startsWith('_'))");
  const text = "<h1>Dinner at ours</h1><p>Saturday, 7pm. Bring the good olive oil. Reply by fax.</p>";
  for (const dots of [384, 576]) {
    for (const form of [null, ...forms]) {
      const attrs = `${form ? `data-form="${form}" ` : ""}data-checks="reply keep"`;
      const html = `<article ${attrs}>${text}<img src="photo:0"></article>`;
      const want = await alone({ ...original, html }, dots, [photos[1]]);
      const sent = `<article data-form="light"><p>See this.</p><img src="photo:0"></article>${attach(original, attrs, `${text}<img src="photo:1">`)}`;
      const got = await draw({ ...current, html: sent }, dots, photos);
      equal(
        got.sheets.map((s) => s.form),
        ["light", "attached", form ?? "plain"],
        `${form} at ${dots}: sheets`,
      );
      assert.ok(
        got.sheets.every((s) => Number.isInteger(s.top) && Number.isInteger(s.rows)),
        `${form} at ${dots}: whole dots`,
      );
      equal(
        got.sheets.reduce((sum, s) => sum + s.rows, 0),
        got.height,
        `${form} at ${dots}: height`,
      );
      assert.ok((await part(got, 2)) === want, `${form} at ${dots} dots differs from the same fax alone`);
      checks += 2;
    }
    // The comparison can fail: another number is other dots.
    const html = `<article data-form="stamp" data-checks="reply">${text}</article>`;
    const want = await alone({ ...original, html }, dots);
    const other = { ...original, from: { ...margot, handle: ines.handle } };
    const got = await draw(
      { ...current, html: NONE + attach(other, 'data-form="stamp" data-checks="reply"', text) },
      dots,
    );
    assert.ok((await part(got, 1)) !== want, "a changed handle draws the same QR code");
    checks += 1;
  }

  // No cover: the header is the forwarder's, and the fallback line is gone.
  const stamp = attach(original, 'data-form="stamp" data-checks="reply"', text);
  let d = await draw({ ...current, html: NONE + stamp }, 384);
  equal(
    d.sheets.map((s) => s.form),
    ["attached", "stamp"],
    "no cover",
  );
  assert.match(d.sheets[0].text, /FROM: NICHOLAS \+141\*{4}0142 P\.01\/01 FORWARDED BY NICHOLAS$/);
  assert.match(d.sheets[1].text, /FROM: MARGOT \+151\*{4}0188 P\.01\/01 .*\/7K3M9QXA2F\//);
  assert.ok(!d.sheets.some((s) => s.text.includes("FORWARDED FAX")), "the fallback line is drawn");
  checks += 3;

  // A cover is page one, and says how many follow.
  d = await draw({ ...current, html: COVER + stamp }, 384);
  assert.match(d.sheets[0].text, /P\.01\/02 .*02 INCL\. COVER.*PAGE 01 OF 02$/);
  assert.match(d.sheets[1].text, /P\.02\/02 FORWARDED BY NICHOLAS$/);
  assert.match(d.sheets[2].text, /P\.01\/01 .*PAGE 01 OF 01$/);
  checks += 3;
  // What the apps' SheetFields scripts read is the cover.
  equal(await evaluate('document.getElementById("sheet").dataset.form'), "standard", "first sheet");

  // The name in the label is the transmission's, whatever the payload says.
  const lie = `<article data-from="THEO" data-attached="forward"></article>${stamp.replace("<article", '<article data-by="THEO" data-forwarded-by="THEO"')}`;
  d = await draw({ ...current, html: lie }, 384);
  assert.match(d.sheets[0].text, /FORWARDED BY NICHOLAS$/);
  assert.ok(!d.sheets.some((s) => s.text.includes("THEO")), "a name from the payload is drawn");
  checks += 2;

  // Sent again has its own label.
  d = await draw({ ...current, html: COVER + attach(original, 'data-form="stamp"', text, "again") }, 384);
  assert.match(d.sheets[1].text, /P\.02\/02 SENT AGAIN$/);
  checks += 1;

  // A forward of a forward: the second label names who forwarded it first,
  // and that fax's cover keeps the count it had.
  const first = { from: nicholas, to: ines, date: "2026-12-20T18:30:00Z", ref: "FX-000250" };
  const theo = { name: "THEO", number: "+161****0199", handle: "4QP7ZX2M9K" };
  const chain = { from: ines, to: theo, date: "2026-12-29T18:30:00Z", ref: "FX-000304" };
  const second = attach(first, 'data-form="standard"', "<h1>Dinner</h1>");
  d = await draw({ ...chain, html: COVER + second + stamp }, 384);
  equal(
    d.sheets.map((s) => s.form),
    ["standard", "attached", "standard", "attached", "stamp"],
    "a chain",
  );
  assert.match(d.sheets[1].text, /FROM: INES .* P\.02\/03 FORWARDED BY INES$/);
  assert.match(d.sheets[2].text, /P\.01\/02 .*02 INCL\. COVER/);
  assert.match(d.sheets[3].text, /FROM: INES .* P\.03\/03 FORWARDED BY NICHOLAS$/);
  checks += 3;
  // With no cover on the first forward its empty sheet is not drawn or
  // counted, and its name is still in the next label.
  d = await draw({ ...chain, html: NONE + attach(first, "", "") + stamp }, 384);
  equal(
    d.sheets.map((s) => s.form),
    ["attached", "stamp"],
    "an empty attached fax",
  );
  assert.match(d.sheets[0].text, /P\.01\/01 FORWARDED BY NICHOLAS$/);
  checks += 1;

  // To MYSELF: the content alone, then the original with nothing over it.
  d = await draw({ ...current, self: true, html: COVER + stamp }, 384);
  equal(
    d.sheets.map((s) => s.form),
    ["bare", "stamp"],
    "a self send",
  );
  // An original that was a self send has no form or TTI line of its own.
  d = await draw({ ...current, html: NONE + attach(original, 'data-form="stamp" data-self', "<p>Milk</p>") }, 384);
  equal(
    d.sheets.map((s) => [s.form, s.form === "bare" ? s.text : ""]),
    [
      ["attached", ""],
      ["bare", "Milk"],
    ],
    "an attached self send",
  );

  // Malformed values are left out alone, a fifth article is unwrapped, and
  // nothing in an attribute becomes an element.
  const bad = `<article data-attached="forward" data-from="<img src=x>" data-from-number="1 2" data-from-handle="U" data-date="soon" data-ref="X" data-form="stamp"><p>x</p></article>`;
  d = await draw({ ...current, html: NONE + bad.repeat(4) }, 384);
  equal(d.sheets.length, 1 + 2 * 3, "four articles");
  assert.match(d.sheets[0].text, /P\.01\/04 x$/);
  equal(await evaluate('document.querySelectorAll("#sheet img, #sheet [src]").length'), 0, "markup in an attribute");
  const read = await evaluate(`(() => {
    const a = facsimile.sanitize(${JSON.stringify(NONE + bad)}, 0).attached[0];
    return [a.kind, a.form, a.from.number ?? null, a.from.handle ?? null, a.date ?? null, a.ref ?? null];
  })()`);
  equal(read, ["forward", "stamp", null, null, null, null], "malformed attributes");

  // A drawing (data-layer) lies over the sheet and does not move what is under
  // it: black covers, white covers, clear leaves the sheet, and one longer
  // than the sheet lengthens it.
  for (const dots of [384, 576]) {
    const [clear, inked, long] = await evaluate(`[[], [["#000", 0], ["#fff", 20]], [["#000", 1900]]].map((marks) => {
      const c = document.createElement("canvas");
      c.width = 576; c.height = marks.length === 1 ? 1920 : 60;
      const x = c.getContext("2d");
      for (const [ink, y] of marks) { x.fillStyle = ink; x.fillRect(0, y, 576, 20); }
      return c.toDataURL("image/png");
    })`);
    const html = (img) => `<article data-form="stamp"><p>Under it.</p>${img}</article>`;
    const plain = await draw({ ...original, html: html("") }, dots);
    const want = await shoot(plain);
    const layer = '<img src="photo:0" data-layer>';
    const over = await draw({ ...original, html: html(layer) }, dots, [clear]);
    equal(over.height, plain.height, `a clear drawing at ${dots}: height`);
    assert.ok((await shoot(over)) === want, `a clear drawing changes the sheet at ${dots}`);
    const drawn = await draw({ ...original, html: html(layer) }, dots, [inked]);
    equal(drawn.height, plain.height, `a drawing at ${dots}: height`);
    assert.ok((await shoot(drawn)) !== want, `a drawing is not drawn at ${dots}`);
    const at = await evaluate(`(() => {
      const c = document.querySelector("#sheet > .layer"), r = c.getBoundingClientRect();
      const px = (y) => Array.from(c.getContext("2d").getImageData(5, y, 1, 1).data);
      const k = ${dots} / 576;
      return [r.left, r.top, r.width, px(Math.round(10 * k)), px(Math.round(30 * k)), px(Math.round(50 * k))[3]];
    })()`);
    equal(at, [0, 0, dots, [0, 0, 0, 255], [255, 255, 255, 255], 0], `a drawing at ${dots}: place and dots`);
    // Grays are dithered on the sheet's dots: one in four black, and three.
    const [grays] = await evaluate(`[["#aaa", "#555"]].map((tones) => {
      const c = document.createElement("canvas");
      c.width = 1152; c.height = 384;
      const x = c.getContext("2d");
      tones.forEach((tone, i) => { x.fillStyle = tone; x.fillRect(0, i * 192, 1152, 192); });
      return c.toDataURL("image/png");
    })`);
    await draw({ ...original, html: html(layer) }, dots, [grays]);
    const shares = await evaluate(`(() => {
      const c = document.querySelector("#sheet > .layer"), n = 48;
      return [0, ${dots} / 6].map((y) => {
        const p = c.getContext("2d").getImageData(0, y, n, n).data;
        let black = 0, other = 0;
        for (let i = 0; i < p.length; i += 4) { if (p[i] === 0) black++; else if (p[i] !== 255) other++; if (p[i + 3] !== 255) other++; }
        return [Math.round((64 * black) / (n * n)), other];
      });
    })()`);
    equal(
      shares,
      [
        [16, 0],
        [48, 0],
      ],
      `a drawing's grays at ${dots}`,
    );
    const tall = await draw({ ...original, html: html(layer) }, dots, [long]);
    equal(tall.height, Math.round((1920 * dots) / 576), `a long drawing at ${dots}: height`);
    checks += 3;
  }

  // Under a drawing the apps send an RE line and a message with nothing typed
  // as a word joiner. They take the place of typed ones, on every form.
  const manifest = JSON.parse(readFileSync(new URL("../public/render/manifest.json", import.meta.url), "utf8"));
  for (const dots of [384, 576]) {
    for (const form of [...manifest.forms, { id: "", re: true }]) {
      const html = (words) =>
        `<article${form.id && ` data-form="${form.id}"`}>${form.re ? `<h1>${words}</h1>` : ""}<p>${words}</p></article>`;
      const typed = await draw({ ...original, html: html("W") }, dots);
      const blank = await draw({ ...original, html: html("\u2060") }, dots);
      equal(blank.height, typed.height, `blank lines on ${form.id || "no form"} at ${dots}: height`);
      checks += 1;
    }
  }

  // One article again leaves one sheet and no trace of the last.
  d = await draw({ ...original, html: COVER }, 384);
  equal(d.sheets.length, 1, "one article");
  equal(d.sheets[0].rows, d.height, "one article's height");
  return checks;
}

const chrome = findChrome();
if (chrome) {
  const page = new URL("../public/render/index.html", import.meta.url).href;
  console.log(`render: ${await withPage(chrome, page, checkAttached)} attached fax checks passed`);
} else {
  console.log("render: attached fax checks SKIPPED, no Chrome found (set CHROME to its path)");
}
