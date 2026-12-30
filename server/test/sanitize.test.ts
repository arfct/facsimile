import { describe, expect, it } from "vitest";
import { articleBytes, sanitize } from "../src/sanitize";

const cases: [string, string, number?][] = [
  ["<article><p>Hello</p></article>", "<article><p>Hello</p></article>"],
  ["<script>alert(1)</script><p>x</p>", "<p>x</p>"],
  ['<img src="x" onerror="alert(1)">', ""],
  ['<img src="http://evil.example/a.png">', ""],
  ['<img src="photo:0" onerror="alert(1)" width="9">', '<img src="photo:0">', 1],
  ['<img src="photo:3">', "", 2],
  ['<img src="photo:00">', '<img src="photo:0">', 1],
  ['<img src="photo:0" data-dither="dbs" data-levels>', '<img src="photo:0" data-dither="dbs" data-levels="">', 1],
  [
    '<img src="photo:0" data-dither="halftone" data-levels="x">',
    '<img src="photo:0" data-dither="halftone" data-levels="">',
    1,
  ],
  ['<img src="photo:0" data-dither="javascript:x">', '<img src="photo:0">', 1],
  ['<img src="photo:0" data-standard data-contrast="1" data-fine>', '<img src="photo:0" data-contrast="">', 1],
  ['<img data-layer="x" src="photo:0" style="top:0">', '<img src="photo:0" data-layer="">', 1],
  ["<p data-layer>a</p>", "<p>a</p>"],
  ['<p data-dither="dbs" data-levels>a</p>', "<p>a</p>"],
  ['<style>p{color:red}</style><p style="color:red">x</p>', "<p>x</p>"],
  ['<a href="javascript:alert(1)">click</a>', "click"],
  ['<p><a href="https://example.com">link</a></p>', "<p>link</p>"],
  ['<svg onload="alert(1)"><circle/><script>alert(2)</script></svg>after', "after"],
  ["<math><mi>x</mi></math>after", "after"],
  ['<iframe src="https://x"></iframe>ok', "ok"],
  ["<!-- secret --><p>x</p>", "<p>x</p>"],
  ["<!doctype html><p>x</p>", "<p>x</p>"],
  ['<div><span class="center right evil">x</span></div>', "x"],
  ['<p class="center evil" id="a" data-x="1">x</p>', '<p class="center">x</p>'],
  [
    '<article data-form="stamp" data-checks="reply BAD keep" data-x="1" onclick="x"><h1>RE</h1></article>',
    '<article data-form="stamp" data-checks="reply keep"><h1>RE</h1></article>',
  ],
  ['<article data-form="../../etc"><p>x</p></article>', "<article><p>x</p></article>"],
  ['<article><article data-form="x"><p>y</p></article></article>', "<article><p>y</p></article>"],
  ["<noscript><p>x</p></noscript>ok", "ok"],
  ["<textarea><script>alert(1)</script></textarea>ok", "ok"],
  ["<template><img src=x onerror=alert(1)></template>ok", "ok"],
  ['<form action="/x"><input value="a"><button>b</button></form>ok', "ok"],
  ['<object data="x"></object><embed src="x">ok', "ok"],
  ['<link rel="stylesheet" href="x"><meta http-equiv="refresh" content="0;url=x"><base href="x">ok', "ok"],
  ['<table><tr><td onmouseover="x">1</td></tr></table>', "<table><tr><td>1</td></tr></table>"],
  ["<p>a &lt;script&gt; b</p>", "<p>a &lt;script&gt; b</p>"],
  [
    "<b><i><u><s><small><em><strong>x</strong></em></small></s></u></i></b>",
    "<b><i><u><s><small><em><strong>x</strong></em></small></s></u></i></b>",
  ],
];

describe("sanitize", () => {
  for (const [input, expected, photos] of cases) {
    it(input.slice(0, 60), async () => {
      expect(await sanitize(input, photos ?? 0)).toBe(expected);
    });
  }

  it("leaves no script, handler, style or URL in a pile of junk", async () => {
    const junk = [
      "<scr<script>ipt>alert(1)</script>",
      '<img/src="x"/onerror=alert(1)>',
      "<svg><p><style><img src=x onerror=alert(1)></style></p></svg>",
      "<math><mtext><table><mglyph><style><img src=x onerror=alert(1)>",
      '<p title="</p><script>alert(1)</script>">x</p>',
      '<IMG SRC="jav&#x09;ascript:alert(1)">',
      '<body onload="alert(1)"><p>x</p></body>',
      '<p style="background:url(javascript:alert(1))">x</p>',
      "<xmp><script>alert(1)</script></xmp>",
      "<plaintext><script>alert(1)</script>",
    ].join("");
    const out = (await sanitize(junk, 0)).toLowerCase();
    expect(out).not.toMatch(/<script|<style|<svg|<math|<img|onerror|onload|javascript:|style=|title=/);
  });
});

// docs/plans/2026-12-29-forward-and-resend.md, "The payload, exactly".
describe("attached faxes", () => {
  const COVER = '<article data-form="standard"><h1>Dinner</h1><p>You should come too.</p></article>';
  const FALLBACK = '<p data-fallback="">FORWARDED FAX. FROM MARGOT, 12 DEC 2026 09:14, FX-000218.</p>';
  const ATTACHED =
    '<article data-attached="forward" data-form="stamp" data-checks="reply keep" data-from="MARGOT" ' +
    'data-from-number="+151****0188" data-from-handle="7K3M9QXA2F" data-to="NICHOLAS" ' +
    'data-to-number="+141****0142" data-to-handle="9QXA27K3MF" data-date="2026-12-12T17:14:00Z" ' +
    `data-ref="FX-000218" data-self="">${FALLBACK}<h1>Dinner at ours</h1><p>Saturday, 7pm.</p></article>`;
  // What is left of an attached article with these attributes.
  const kept = async (attrs: string) => {
    const out = await sanitize(`<article></article><article data-attached="forward" ${attrs}></article>`, 0);
    return out.slice('<article></article><article data-attached="forward"'.length, -"></article>".length).trim();
  };

  it("keeps an attached article and every listed attribute", async () => {
    expect(await sanitize(COVER + ATTACHED, 0)).toBe(COVER + ATTACHED);
    const again = ATTACHED.replace('"forward"', '"again"');
    expect(await sanitize(`<article></article>\n${again}`, 0)).toBe(`<article></article>\n${again}`);
  });

  it("drops an attribute that is not listed", async () => {
    expect(await kept('data-from="MARGOT" class="center" id="a" onclick="x()" style="x" data-by="THEO"')).toBe(
      'data-from="MARGOT"',
    );
  });

  it("drops a malformed attribute alone", async () => {
    const bad = [
      'data-form="../x"',
      'data-from=""',
      'data-from=" MARGOT"',
      `data-from="${"W".repeat(97)}"`,
      'data-from="A&#10;B"',
      'data-from-number="+15105550188"',
      'data-from-number="+151****018"',
      'data-from-number="margot@example.com"',
      'data-from-number="javascript:x"',
      'data-from-handle="7K3M9QXA2"',
      'data-from-handle="7K3M9QXA2U"',
      'data-from-handle="7k3m9qxa2f"',
      'data-to-number="0188"',
      'data-to-handle="7K3M9QXA2F/X"',
      'data-date="12 DEC 2026"',
      'data-date="2026-13-12T17:14:00Z"',
      'data-ref="FX-1"',
      'data-self="yes"',
    ];
    for (const attr of bad) {
      const next = attr.startsWith("data-to=") ? 'data-from="MARGOT"' : 'data-to="NICHOLAS"';
      expect(await kept(`${attr} ${next}`), attr).toBe(next);
    }
  });

  it("keeps each form of number the server gives out", async () => {
    const numbers = ["+151****0188", "+445*****0123", "+1234567", "m***@example.com", "~7K3M9QXA2F", "FACSIMILE.FYI"];
    for (const n of numbers) expect(await kept(`data-from-number="${n}"`), n).toBe(`data-from-number="${n}"`);
  });

  it("writes a name back encoded, whatever it holds", async () => {
    expect(await kept(`data-from='A &amp; B &lt;"X"&gt; &#39;&#x43;'`)).toBe(
      `data-from="A &amp; B &lt;&quot;X&quot;&gt; 'C"`,
    );
    expect(await kept('data-from="&constructor; &#0;"')).toBe('data-from="&amp;constructor; \ufffd"');
    expect(await kept('data-from="<article data-attached=&quot;forward&quot;>"')).toBe(
      'data-from="&lt;article data-attached=&quot;forward&quot;&gt;"',
    );
  });

  it("keeps data-fallback only on a p directly in an attached article", async () => {
    const input =
      "<article><p data-fallback>a</p></article>" +
      '<article data-attached="forward"><h1 data-fallback>b</h1><blockquote><p data-fallback>c</p></blockquote>' +
      '<p class="center" data-fallback="x">d</p><p>e</p></article><p data-fallback>f</p>';
    expect(await sanitize(input, 0)).toBe(
      "<article><p>a</p></article>" +
        '<article data-attached="forward"><h1>b</h1><blockquote><p>c</p></blockquote>' +
        '<p data-fallback="" class="center">d</p><p>e</p></article><p>f</p>',
    );
  });

  it("unwraps a fifth article, a nested one, and one that is not attached", async () => {
    const one = '<article data-attached="forward"><p>x</p></article>';
    expect(await sanitize(`<article></article>${one.repeat(4)}`, 0)).toBe(
      `<article></article>${one.repeat(3)}<p>x</p>`,
    );
    expect(await sanitize(`<article><p>a</p>${one}</article>${one}`, 0)).toBe(
      `<article><p>a</p><p>x</p></article>${one}`,
    );
    for (const attrs of ["", 'data-attached="copy"', 'data-form="stamp" data-from="MARGOT"']) {
      expect(await sanitize(`${COVER}<article ${attrs}><p>x</p></article>`, 0)).toBe(`${COVER}<p>x</p>`);
    }
    // The first article is the cover, whatever it says.
    expect(await sanitize(one, 0)).toBe("<article><p>x</p></article>");
  });

  it("filters an attached article's content as the first one's", async () => {
    expect(
      await sanitize(
        '<article></article><article data-attached="forward"><script>x</script><p onclick="x">a</p>' +
          '<img src="photo:1" onerror="x"><img src="photo:2"></article>',
        2,
      ),
    ).toBe('<article></article><article data-attached="forward"><p>a</p><img src="photo:1"></article>');
  });

  it("measures each article, and the parts add up", async () => {
    const out = await sanitize(`x${COVER} ${ATTACHED}é`, 0);
    const sizes = articleBytes(out);
    expect(sizes).toEqual([COVER.length + 2, ATTACHED.length + 2]);
    expect(articleBytes(COVER)).toEqual([COVER.length]);
  });
});
