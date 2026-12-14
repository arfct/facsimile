import { describe, expect, it } from "vitest";
import { sanitize } from "../src/sanitize";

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
  [
    '<img src="photo:0" data-standard data-contrast="1" data-fine>',
    '<img src="photo:0" data-contrast="" data-standard="">',
    1,
  ],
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
