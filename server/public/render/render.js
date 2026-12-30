// Facsimile renderer.
//
//   await window.facsimile.render(transmission, { dots: 384, photos: [url, ...] })
//   // -> { width: 384, height: 1260 }
//
// Classic script, no modules and no fetch(), so the page works from a
// file:// URL in a WKWebView as well as over http. The form templates and the
// payload allowlist arrive in bundle.js (window.facsimileBundle), which
// scripts/build-forms.mjs generates from public/forms/*.html and
// src/allow.json.
(() => {
  const BUNDLE = window.facsimileBundle;
  const ALLOW = BUNDLE.allow;
  const ELEMENTS = new Set(ALLOW.elements);
  const DROP = new Set(ALLOW.dropWithContent);
  const CLASSES = new Set(ALLOW.classes);
  const NAME = new RegExp(ALLOW.namePattern);
  const PHOTO = new RegExp(ALLOW.photoPattern);
  // The longest a drawing is, in sheet widths.
  const MAX_LAYER = 20;
  const DITHER = new Set(ALLOW.dither);
  const ATTACHED = Object.entries(ALLOW.attached).map(([name, pattern]) => [name, new RegExp(pattern, "u")]);

  const BOARD = 384; // the design board's dots; figures in templates are in these
  const CAP = 0.712; // fitted-line height: round(size * CAP) + 2
  const FLEX_URL = "../fonts/RobotoFlex.woff2";
  const MONTHS = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"];

  // Board chart: groups of bars 8, 6, 4, 3, 2 and 1 dots wide, start and end in board dots.
  const CHART = [
    [8, 0, 56],
    [6, 62, 116],
    [4, 124, 176],
    [3, 186, 237],
    [2, 248, 302],
    [1, 310, 365],
  ];

  // ---------------------------------------------------------------- sanitising

  // An article's form and check boxes, into `out`.
  function readForm(article, out) {
    const form = article.getAttribute("data-form");
    if (form && NAME.test(form)) out.form = form;
    const checks = (article.getAttribute("data-checks") || "").split(/\s+/).filter((c) => NAME.test(c));
    for (const c of checks.slice(0, ALLOW.maxChecks)) out.checks.add(c);
  }

  // An attached fax's own fields, as a transmission has them, or null when
  // `article` is not one. An attribute that does not match its pattern is
  // left out alone; the values are only ever set as text.
  function readAttached(article) {
    const a = {};
    for (const [name, pattern] of ATTACHED) {
      const value = article.getAttribute(name);
      if (value !== null && pattern.test(value)) a[name] = value;
    }
    if (!a["data-attached"]) return null;
    return {
      kind: a["data-attached"],
      from: { name: a["data-from"], number: a["data-from-number"], handle: a["data-from-handle"] },
      to: { name: a["data-to"], number: a["data-to-number"], handle: a["data-to-handle"] },
      date: a["data-date"],
      ref: a["data-ref"],
      self: "data-self" in a,
      form: null,
      checks: new Set(),
      nodes: [],
    };
  }

  // Filters a payload to the allowlist. Returns detached nodes built in this
  // document; nothing from the parsed document is inserted directly.
  // `attached` has the attached faxes, in order; everything outside them is
  // the sender's own sheet.
  function sanitize(html, photoCount) {
    const out = { form: null, checks: new Set(), nodes: [], attached: [] };
    if (typeof html !== "string") return out;
    if (new TextEncoder().encode(html).length > ALLOW.maxBytes * 4) return out;
    const doc = new DOMParser().parseFromString(html, "text/html");
    const body = doc.body;
    if (!body) return out;
    const [root, ...later] = Array.from(body.children).filter((e) => e.localName === "article");
    if (root) readForm(root, out);
    const attached = later
      .map((article) => ({ article, fax: readAttached(article) }))
      .filter((a) => a.fax)
      .slice(0, ALLOW.maxArticles - 1);
    // Not copied where they are met: the attached faxes, and the line in each
    // that is there for a renderer that does not know them.
    const skip = new Set();
    for (const { article } of attached) {
      skip.add(article);
      for (const e of article.children) if (e.localName === "p" && e.hasAttribute("data-fallback")) skip.add(e);
    }
    const copy = (src, into) => {
      for (const node of Array.from(src.childNodes)) {
        if (skip.has(node)) continue;
        if (node.nodeType === Node.TEXT_NODE) {
          into.push(document.createTextNode(node.nodeValue));
          continue;
        }
        if (node.nodeType !== Node.ELEMENT_NODE) continue;
        if (node.namespaceURI !== "http://www.w3.org/1999/xhtml") continue;
        const tag = node.localName;
        if (DROP.has(tag)) continue;
        if (!ELEMENTS.has(tag) || tag === "article") {
          copy(node, into);
          continue;
        }
        let el;
        if (tag === "img") {
          const m = PHOTO.exec(node.getAttribute("src") || "");
          if (!m || Number(m[1]) >= photoCount) continue;
          el = document.createElement("img");
          el.setAttribute("data-photo", m[1]);
          const dither = node.getAttribute("data-dither");
          if (DITHER.has(dither)) el.setAttribute("data-dither", dither);
          for (const flag of ["data-levels", "data-contrast", "data-layer"]) {
            if (node.hasAttribute(flag)) el.setAttribute(flag, "");
          }
        } else {
          el = document.createElement(tag);
        }
        const cls = (node.getAttribute("class") || "").split(/\s+/).filter((c) => CLASSES.has(c));
        if (cls.length) el.className = cls.join(" ");
        if (tag !== "img") {
          const kids = [];
          copy(node, kids);
          el.append(...kids);
        }
        into.push(el);
      }
    };
    copy(body, out.nodes);
    for (const { article, fax } of attached) {
      readForm(article, fax);
      copy(article, fax.nodes);
      out.attached.push(fax);
    }
    return out;
  }

  // ---------------------------------------------------------------- filled text

  const pad2 = (n) => String(n).padStart(2, "0");

  // A count from 1 to 99 in words, for the one slogan that spells it out
  // (PAGE ONE OF THREE on 06, docs/design/wording.md, "Mechanics").
  const ONES = ["ZERO", "ONE", "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT", "NINE", "TEN"].concat([
    "ELEVEN",
    "TWELVE",
    "THIRTEEN",
    "FOURTEEN",
    "FIFTEEN",
    "SIXTEEN",
    "SEVENTEEN",
    "EIGHTEEN",
    "NINETEEN",
  ]);
  const TENS = ["", "", "TWENTY", "THIRTY", "FORTY", "FIFTY", "SIXTY", "SEVENTY", "EIGHTY", "NINETY"];
  const words = (n) => (n < 20 ? ONES[n] : `${TENS[Math.floor(n / 10)]}${n % 10 ? `-${ONES[n % 10]}` : ""}`);

  // An email address prints where the number would, upper-cased. One longer
  // than ADDRESS_MAX keeps its start and its end around an ellipsis, so it
  // stays inside the FAX NO. field and the TTI line at every width.
  const ADDRESS_MAX = 24;
  function formatAddress(a) {
    const c = Array.from(a.toUpperCase());
    if (c.length <= ADDRESS_MAX) return c.join("");
    const head = 9;
    const tail = ADDRESS_MAX - head - 3;
    return `${c.slice(0, head).join("")}...${c.slice(-tail).join("")}`;
  }

  function formatNumber(n) {
    if (typeof n !== "string") return "";
    if (n.includes("@")) return formatAddress(n);
    const m = /^\+1(\d{3})(\d{3})(\d{4})$/.exec(n);
    if (m) return `+1 ${m[1]} ${m[2]} ${m[3]}`;
    return n;
  }

  function values(t) {
    const date = new Date(t.date);
    const ok = !Number.isNaN(date.getTime());
    const day = ok ? `${pad2(date.getDate())} ${MONTHS[date.getMonth()]} ${date.getFullYear()}` : "";
    const time = ok ? `${pad2(date.getHours())}:${pad2(date.getMinutes())}` : "";
    const pagesN = Math.max(1, Math.min(99, Number(t.pages) || 1));
    const pageN = Math.max(1, Math.min(99, Number(t.page) || 1));
    const pages = pad2(pagesN);
    const page = pad2(pageN);
    const from = t.from || {};
    const to = t.to || {};
    const up = (s) => String(s || "").toUpperCase();
    const v = {
      ref: up(t.ref),
      "from.name": up(from.name),
      "from.number": formatNumber(from.number),
      "to.name": up(to.name),
      "to.number": formatNumber(to.number),
      day,
      date: `${day}  ${time}`,
      time,
      start: ok ? `${pad2(date.getMonth() + 1)}-${pad2(date.getDate())} ${time}` : "",
      pages,
      page,
      "pages.n": String(pagesN),
      "page.n": String(pageN),
      "pages.word": words(pagesN),
      "page.word": words(pageN),
      "pages.unit": pagesN === 1 ? "PAGE" : "PAGES",
    };
    v.link = formatLink(from.handle, from.name);
    v.tti = `${day} ${time}   FROM: ${v["from.name"]}  ${v["from.number"]}   P.${page}/${pages}`;
    v.ttiParts = { day, time, name: v["from.name"], number: v["from.number"], page, pages };
    return v;
  }

  // The sender's link (docs/plans/2026-12-12-deep-links.md, "The format"),
  // upper case so a QR code can use alphanumeric mode. The handle is 10
  // characters of Crockford base32; anything else prints no link. The name is
  // cut to 32 characters and percent-encoded, with the characters
  // encodeURIComponent leaves alone that fall outside the QR alphanumeric set
  // encoded as well. A missing name leaves the name segment off.
  const HANDLE = /^[0-9A-HJKMNP-TV-Z]{10}$/;
  const LINK_NAME_MAX = 32;
  function formatLink(handle, name) {
    const h = String(handle || "").toUpperCase();
    if (!HANDLE.test(h)) return "";
    const n = Array.from(
      String(name || "")
        .toUpperCase()
        .trim(),
    )
      .slice(0, LINK_NAME_MAX)
      .join("")
      .trim();
    const enc = encodeURIComponent(n).replace(/[!'()~]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
    return `HTTPS://FACSIMILE.FYI/TO/${h}${enc ? `/${enc}` : ""}`;
  }

  const fill = (pattern, v) => pattern.replace(/\{([a-z.]+)\}/g, (_, k) => (k in v ? v[k] : ""));

  // ---------------------------------------------------------------- pixel type

  // Small type is Integer Roboto Flex and Integer Roboto Flex Compact: variable fonts with
  // one bitmap drawing per whole pixel size from 7 to 26 (the stepped `opsz`
  // axis, picked by `font-optical-sizing: auto`) in Regular, Medium and Bold
  // (`wght` 400, 500, 700). A font pixel is a dot when the font size is a
  // whole number of CSS pixels and the text starts on a whole dot.
  const PIXEL_MIN = 7;
  const PIXEL_MAX = 26;
  // Pixel roles: size in dots on the 384-dot board (cover-sheets.md, "Type").
  const PIXEL_ROLES = { tti: 17, value: 15, text: 13, row: 11, label: 10 };
  // Sizes agreed per head where they differ from the rule in pixelSize().
  const PIXEL_AGREED = { 576: { text: 20 } };
  // Values: Medium where Medium has its own drawing at the grid, otherwise the
  // same drawing as Regular.
  const VALUE_WEIGHT = 500;

  // A role's size at a head `dots` wide: the board size scaled to the head,
  // rounded down to a whole pixel, within the grids the fonts have.
  function pixelSize(board, dots) {
    const px = Math.floor((board * dots) / BOARD + 1e-9);
    return Math.min(PIXEL_MAX, Math.max(PIXEL_MIN, px));
  }

  function pixelSizes(dots) {
    const out = {};
    for (const [role, board] of Object.entries(PIXEL_ROLES)) {
      out[role] = PIXEL_AGREED[dots]?.[role] ?? pixelSize(board, dots);
    }
    return out;
  }

  // The TTI line at its size, or a grid smaller when it is too wide. At the
  // smaller grid the gaps close to two spaces and then the sender's name is cut.
  function fitTti(el, v, size) {
    const fits = () => el.scrollWidth <= el.clientWidth;
    for (const px of [size, Math.max(PIXEL_MIN, size - 1)]) {
      el.style.fontSize = `${px}px`;
      if (fits()) return { size: px, text: el.textContent };
    }
    const p = v.ttiParts;
    const line = (name, gap) =>
      `${p.day} ${p.time}${gap}FROM: ${name ? `${name}  ` : ""}${p.number}${gap}P.${p.page}/${p.pages}`.replace(
        /\s+$/,
        "",
      );
    el.textContent = line(p.name, "  ");
    let name = Array.from(p.name);
    while (!fits() && name.length > 0) {
      name = name.slice(0, -1);
      el.textContent = line(name.length ? `${name.join("").trimEnd()}.` : "", "  ");
    }
    return { size: Math.max(PIXEL_MIN, size - 1), text: el.textContent };
  }

  // Moves each element whose own text is set in Integer Roboto Flex so its first
  // line starts on a whole dot, across and down. Centred text, half-leading
  // and flex centring can each leave half a dot.
  function snapPixelText(sheet) {
    const range = document.createRange();
    for (const el of Array.from(sheet.querySelectorAll("*"))) {
      if (!/Integer Roboto Flex/.test(getComputedStyle(el).fontFamily)) continue;
      const t = Array.from(el.childNodes).find((n) => n.nodeType === 3 && n.data.trim());
      if (!t) continue;
      // From the first letter to the end of the node: WebKit snaps the box of
      // a single character to whole pixels, but not the box of a run.
      range.setStart(t, t.data.search(/\S/));
      range.setEnd(t, t.data.length);
      const r = range.getClientRects()[0];
      if (!r) continue;
      const dx = r.left - Math.round(r.left);
      const dy = r.top - Math.round(r.top);
      if (Math.abs(dx) < 0.01 && Math.abs(dy) < 0.01) continue;
      const cs = getComputedStyle(el);
      if (cs.position === "static") el.style.position = "relative";
      el.style.left = `${(Number.parseFloat(el.style.left) || 0) - dx}px`;
      el.style.top = `${(Number.parseFloat(el.style.top) || 0) - dy}px`;
    }
  }

  // ---------------------------------------------------------------- fitted lines

  let measureSpan = null;
  let baselineEm = null;
  const faces = new Map();
  const bearings = new Map();
  const solved = new Map();

  function measurer() {
    if (measureSpan) return measureSpan;
    const box = document.createElement("div");
    box.id = "measure";
    measureSpan = document.createElement("span");
    box.append(measureSpan);
    document.body.append(box);
    return measureSpan;
  }

  function setVariation(el, size, wght, wdth, opsz) {
    el.style.fontSize = `${size}px`;
    el.style.fontWeight = String(wght);
    el.style.fontVariationSettings = `"wght" ${wght}, "wdth" ${wdth}, "opsz" ${opsz}`;
  }

  // Advance width of the shaped line, kerning on, in board dots.
  function advance(text, size, wght, wdth, opsz) {
    const s = measurer();
    setVariation(s, size, wght, wdth, opsz);
    s.style.letterSpacing = "0px";
    s.textContent = text;
    return s.getBoundingClientRect().width;
  }

  // Where the baseline sits in a line-height: 1 span, as a fraction of the size.
  function baseline() {
    if (baselineEm !== null) return baselineEm;
    const s = measurer();
    setVariation(s, 1000, 400, 100, 144);
    s.textContent = "H";
    const probe = document.createElement("span");
    probe.style.display = "inline-block";
    probe.style.width = "0px";
    probe.style.height = "0px";
    probe.style.verticalAlign = "baseline";
    s.append(probe);
    baselineEm = (probe.getBoundingClientRect().top - s.getBoundingClientRect().top) / 1000;
    probe.remove();
    return baselineEm;
  }

  async function face(wght, wdth) {
    const fam = `fx-${wght}-${Math.round(wdth * 1000)}`;
    if (!faces.has(fam)) {
      const f = new FontFace(fam, `url(${FLEX_URL})`, { weight: String(wght), stretch: `${wdth}%` });
      faces.set(
        fam,
        f.load().then(() => {
          document.fonts.add(f);
          return fam;
        }),
      );
    }
    return faces.get(fam);
  }

  // Left and right side bearings of one character, in ems, read from a
  // canvas raster so that it works where measureText's bounding box does not
  // (WebKit reports the advance there).
  async function sideBearings(ch, wght, wdth, opsz) {
    const key = `${ch}|${wght}|${wdth}|${opsz}`;
    if (bearings.has(key)) return bearings.get(key);
    const fam = await face(wght, wdth);
    const F = opsz;
    const k = Math.max(1, Math.ceil(600 / F));
    const W = F * 3 * k;
    const H = F * 2 * k;
    const c = document.createElement("canvas");
    c.width = W;
    c.height = H;
    const ctx = c.getContext("2d", { willReadFrequently: true });
    ctx.scale(k, k);
    ctx.font = `${wght} ${F}px "${fam}"`;
    ctx.fillStyle = "#000";
    ctx.textBaseline = "alphabetic";
    const x0 = F;
    ctx.fillText(ch, x0, F * 1.3);
    const adv = ctx.measureText(ch).width;
    const data = ctx.getImageData(0, 0, W, H).data;
    let left = -1;
    let right = -1;
    for (let x = 0; x < W && left < 0; x++) {
      for (let y = 0; y < H; y++) {
        if (data[(y * W + x) * 4 + 3] > 0) {
          left = x;
          break;
        }
      }
    }
    for (let x = W - 1; x >= 0 && right < 0; x--) {
      for (let y = 0; y < H; y++) {
        if (data[(y * W + x) * 4 + 3] > 0) {
          right = x + 1;
          break;
        }
      }
    }
    const r = left < 0 ? { lsb: 0, rsb: 0 } : { lsb: (left / k - x0) / F, rsb: (x0 + adv - right / k) / F };
    bearings.set(key, r);
    return r;
  }

  // Ink width: first glyph's left edge to last glyph's right edge, in board dots.
  async function ink(text, size, wght, wdth, opsz) {
    const chars = Array.from(text.replace(/\s+$/, "").replace(/^\s+/, ""));
    const a = await sideBearings(chars[0], wght, wdth, opsz);
    const b = await sideBearings(chars[chars.length - 1], wght, wdth, opsz);
    return { ink: advance(text, size, wght, wdth, opsz) - (a.lsb + b.rsb) * size, lsb: a.lsb * size };
  }

  // Bearings change little with wdth, so the bisection uses bearings at the
  // current bracket's ends interpolated, then one exact check at the end.
  async function solveWdth(text, target, size, wght, opsz, lo, hi) {
    const at = async (w) => (await ink(text, size, wght, w, opsz)).ink;
    if ((await at(lo)) > target) return { wdth: lo, state: "wide" };
    if ((await at(hi)) < target) return { wdth: hi, state: "narrow" };
    const chars = Array.from(text.trim());
    const a = chars[0];
    const z = chars[chars.length - 1];
    const bLo = await sideBearings(a, wght, lo, opsz);
    const bHi = await sideBearings(a, wght, hi, opsz);
    const zLo = await sideBearings(z, wght, lo, opsz);
    const zHi = await sideBearings(z, wght, hi, opsz);
    const approx = (w) => {
      const t = (w - lo) / (hi - lo);
      const lsb = bLo.lsb + (bHi.lsb - bLo.lsb) * t;
      const rsb = zLo.rsb + (zHi.rsb - zLo.rsb) * t;
      return advance(text, size, wght, w, opsz) - (lsb + rsb) * size;
    };
    let l = lo;
    let h = hi;
    for (let i = 0; i < 24; i++) {
      const mid = (l + h) / 2;
      if (approx(mid) < target) l = mid;
      else h = mid;
    }
    // Refine with exact bearings at the answer: a secant step on the true ink.
    let w = Math.round(l * 100) / 100;
    for (let i = 0; i < 3; i++) {
      const i0 = await at(w);
      const err = target - i0;
      if (Math.abs(err) < 0.05) break;
      const w2 = Math.min(hi, Math.max(lo, w + 0.5));
      const i1 = await at(w2);
      const slope = (i1 - i0) / (w2 - w) || 1;
      w = Math.min(hi, Math.max(lo, Math.round((w + err / slope) * 100) / 100));
    }
    return { wdth: w, state: "ok" };
  }

  // cover-sheets.md, "A fitted line is solved, not scaled", steps 1 to 4.
  async function solveFit(spec) {
    const key = JSON.stringify(spec);
    if (solved.has(key)) return solved.get(key);
    const { text, target, wght, opsz } = spec;
    const lo = spec.minWdth ?? 25;
    const hi = spec.maxWdth ?? 151;
    let size = spec.size;
    let r = await solveWdth(text, target, size, wght, opsz, lo, hi);
    while (r.state === "wide" && size > 8) {
      size -= 1;
      r = await solveWdth(text, target, size, wght, opsz, lo, hi);
    }
    while (r.state === "narrow" && spec.grow && size < spec.grow) {
      size += 1;
      r = await solveWdth(text, target, size, wght, opsz, lo, hi);
    }
    let track = 0;
    const n = Array.from(text).length;
    const m = await ink(text, size, wght, r.wdth, opsz);
    if (r.state === "narrow" && n > 1) track = (target - m.ink) / (n - 1);
    const out = {
      text,
      size,
      wght,
      wdth: Math.round(r.wdth * 10) / 10,
      wdthExact: r.wdth,
      opsz,
      track: Math.round(track * 100) / 100,
      trackExact: track,
      lsb: m.lsb,
      ink: Math.round((m.ink + track * (n - 1)) * 100) / 100,
      target,
      height: Math.round(size * CAP) + 2,
    };
    solved.set(key, out);
    return out;
  }

  function opszFor(size) {
    if (size >= 30) return 144;
    if (size >= 22) return 60;
    return 30;
  }

  async function drawFit(el, v, d) {
    const text = fill(el.getAttribute("data-fit"), v).replace(/\s+$/, "");
    if (!text.trim()) {
      el.remove();
      return null;
    }
    const size = Number(el.getAttribute("data-size") || 96);
    const spec = {
      text,
      target: Math.round((el.clientWidth / d) * 100) / 100,
      size,
      wght: Number(el.getAttribute("data-wght") || 700),
      opsz: Number(el.getAttribute("data-opsz") || opszFor(size)),
      grow: el.hasAttribute("data-grow") ? Number(el.getAttribute("data-grow")) : null,
      maxWdth: el.hasAttribute("data-max-wdth") ? Number(el.getAttribute("data-max-wdth")) : null,
    };
    const f = await solveFit(spec);
    el.style.height = `${Math.round(f.height * d)}px`;
    const span = document.createElement("span");
    setVariation(span, f.size * d, f.wght, f.wdthExact, f.opsz);
    span.style.letterSpacing = `${f.trackExact * d}px`;
    span.style.left = `${-f.lsb * d}px`;
    span.style.top = `${(f.height - 1 - baseline() * f.size) * d}px`;
    span.textContent = text;
    el.replaceChildren(span);
    el.setAttribute("data-solved", `wght ${f.wght} wdth ${f.wdth} opsz ${f.opsz} size ${f.size} track ${f.track}`);
    return f;
  }

  // ---------------------------------------------------------------- chart and photos

  function drawChart(canvas, dots) {
    const w = canvas.parentElement.clientWidth;
    const h = Math.round((28 * dots) / BOARD);
    canvas.width = w;
    canvas.height = h;
    canvas.style.width = `${w}px`;
    canvas.style.height = `${h}px`;
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "#fff";
    ctx.fillRect(0, 0, w, h);
    ctx.fillStyle = "#000";
    const s = dots / BOARD;
    for (const [bar, start, end] of CHART) {
      const x0 = Math.round(start * s);
      const x1 = Math.min(w, Math.round(end * s));
      for (let x = x0; x + bar <= x1; x += bar * 2) ctx.fillRect(x, 0, bar, h);
    }
  }

  // ---------------------------------------------------------------- gift tag

  // 13 Gift tag. Everything is drawn in whole device dots, in units of
  // dots / 192 rounded to a whole dot (2 at 384, 3 at 576), so the patterns
  // print as they are drawn at every head.
  const unitDots = (dots) => Math.max(1, Math.round(dots / 192));

  // Holiday icons for the strips, 11 by 11, one cell per unit.
  const ICONS = {
    tree: [
      ".....#.....",
      "....###....",
      "...#####...",
      "....###....",
      "...#####...",
      "..#######..",
      "...#####...",
      "..#######..",
      ".#########.",
      "###########",
      "....###....",
    ],
    flake: [
      "#....#....#",
      ".#..###..#.",
      "..#..#..#..",
      "...#.#.#...",
      ".#..###..#.",
      "###########",
      ".#..###..#.",
      "...#.#.#...",
      "..#..#..#..",
      ".#..###..#.",
      "#....#....#",
    ],
    gift: [
      "..##...##..",
      ".#..#.#..#.",
      "..##.#.##..",
      "###########",
      "#....#....#",
      "###########",
      "#....#....#",
      "#....#....#",
      "#....#....#",
      "#....#....#",
      "###########",
    ],
    star: [
      ".....#.....",
      ".....#.....",
      "....###....",
      "###########",
      ".#########.",
      "..#######..",
      "...#####...",
      "...#####...",
      "..###.###..",
      "..##...##..",
      ".#.......#.",
    ],
  };
  const ICON_ORDER = ["tree", "flake", "gift", "flake", "star", "flake"];
  const ICON_SIZE = 11;
  const ICON_GAP = 5;
  const ICON_PAD = 2;

  function blank(canvas, w, h) {
    canvas.width = w;
    canvas.height = h;
    canvas.style.width = `${w}px`;
    canvas.style.height = `${h}px`;
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "#fff";
    ctx.fillRect(0, 0, w, h);
    ctx.fillStyle = "#000";
    return ctx;
  }

  // A strip of icons, as many as fit, centred, 5 units apart.
  function drawIcons(canvas, dots) {
    const u = unitDots(dots);
    const w = canvas.parentElement.clientWidth;
    const ctx = blank(canvas, w, (ICON_SIZE + 2 * ICON_PAD) * u);
    const pitch = ICON_SIZE + ICON_GAP;
    const count = Math.max(1, Math.floor((w / u + ICON_GAP) / pitch));
    const x0 = Math.floor((w - (count * pitch - ICON_GAP) * u) / 2);
    for (let i = 0; i < count; i++) {
      const icon = ICONS[ICON_ORDER[i % ICON_ORDER.length]];
      for (let r = 0; r < ICON_SIZE; r++) {
        for (let c = 0; c < ICON_SIZE; c++) {
          if (icon[r][c] === "#") ctx.fillRect(x0 + (i * pitch + c) * u, (ICON_PAD + r) * u, u, u);
        }
      }
    }
  }

  // The tag behind its content: the top corners cut at 45 degrees, a 1-unit
  // edge, a 1-unit gap, a 6-unit band of diagonal stripes 3 units wide, a
  // 1-unit gap and a 1-dot rule. A hole with a reinforcing ring sits under the
  // band at the top, and a string runs through it to a knot and two ends
  // above the tag. Figures in board dots: string zone 36, cut 44, hole centre
  // 36 below the string zone, hole radius 6, ring radius 12.
  function drawTag(canvas, dots) {
    const tag = canvas.parentElement;
    const w = tag.clientWidth;
    const h = tag.clientHeight;
    const s = dots / BOARD;
    const u = unitDots(dots);
    const top = Math.round(36 * s);
    const cut = Math.round(44 * s);
    const px = new Uint8Array(w * h);
    const edge = u;
    const bandFrom = 2 * u;
    const bandTo = 8 * u;
    const rule = 9 * u;
    for (let y = top; y < h; y++) {
      const ty = y - top;
      const th = h - top;
      for (let x = 0; x < w; x++) {
        const xm = Math.min(x, w - 1 - x);
        const depth = Math.min(xm, ty, th - 1 - ty, (xm + ty - cut) / Math.SQRT2);
        let on = 0;
        if (depth < 0) on = 0;
        else if (depth < edge) on = 1;
        else if (depth < bandFrom) on = 0;
        else if (depth < bandTo) on = (Math.floor(x / u) + Math.floor(y / u)) % 6 < 3 ? 1 : 0;
        else if (depth < rule) on = 0;
        else if (depth < rule + 1) on = 1;
        px[y * w + x] = on;
      }
    }

    // The hole: white inside, a black ring around it, a white gap outside.
    const cx = (w - 1) / 2;
    const cy = top + Math.round(36 * s);
    const hole = 6 * s;
    const ring = 12 * s;
    const clear = ring + u;
    for (let y = Math.floor(cy - clear); y <= Math.ceil(cy + clear); y++) {
      for (let x = Math.floor(cx - clear); x <= Math.ceil(cx + clear); x++) {
        if (x < 0 || y < 0 || x >= w || y >= h) continue;
        const r = Math.hypot(x - cx, y - cy);
        if (r < hole) px[y * w + x] = 0;
        else if (r < ring) px[y * w + x] = 1;
        else if (r < clear) px[y * w + x] = 0;
      }
    }

    // The string: two strands from the hole up to a knot, and two loose ends
    // from the knot, curling out above the tag. Each is stamped in squares a
    // unit wide, over a white halo so it reads across the stripes.
    const knot = [cx, Math.round(top * 0.55)];
    const strands = [
      [[cx - 2 * u, cy], [cx - 22 * s, cy - 40 * s], knot],
      [[cx + 2 * u, cy], [cx + 22 * s, cy - 40 * s], knot],
      [knot, [cx - 36 * s, knot[1] - 22 * s], [cx - 76 * s, 6 * s]],
      [knot, [cx + 30 * s, knot[1] - 24 * s], [cx + 62 * s, 10 * s]],
    ];
    const stamp = (x, y, size, on) => {
      const x0 = Math.round(x - size / 2);
      const y0 = Math.round(y - size / 2);
      for (let j = y0; j < y0 + size; j++) {
        for (let i = x0; i < x0 + size; i++) {
          if (i >= 0 && j >= 0 && i < w && j < h) px[j * w + i] = on;
        }
      }
    };
    const along = (fn) => {
      for (const [a, b, c] of strands) {
        for (let k = 0; k <= 400; k++) {
          const t = k / 400;
          const m = 1 - t;
          fn(m * m * a[0] + 2 * m * t * b[0] + t * t * c[0], m * m * a[1] + 2 * m * t * b[1] + t * t * c[1]);
        }
      }
    };
    along((x, y) => stamp(x, y, 3 * u, 0));
    along((x, y) => stamp(x, y, u, 1));
    stamp(knot[0], knot[1], 3 * u, 1);

    canvas.width = w;
    canvas.height = h;
    canvas.style.width = `${w}px`;
    canvas.style.height = `${h}px`;
    const ctx = canvas.getContext("2d");
    const img = ctx.createImageData(w, h);
    for (let i = 0; i < px.length; i++) {
      const v = px[i] ? 0 : 255;
      img.data[i * 4] = v;
      img.data[i * 4 + 1] = v;
      img.data[i * 4 + 2] = v;
      img.data[i * 4 + 3] = 255;
    }
    ctx.putImageData(img, 0, 0);
  }

  // The sender's link as a QR code: ECC level M, the smallest version that
  // holds it, alphanumeric mode when the text allows, a 4-module quiet zone,
  // and a whole number of device dots per module: 6 at 384 dots (3 units).
  const QR_MODULE = 6;
  const QR_QUIET = 4;
  function drawQr(canvas, text, dots) {
    const q = window.qrcodegen;
    if (!q || !text) {
      canvas.parentElement.remove();
      return null;
    }
    const segs = q.QrSegment.makeSegments(text);
    const code = q.QrCode.encodeSegments(segs, q.QrCode.Ecc.MEDIUM, 1, 40, -1, false);
    const m = Math.max(1, Math.round((QR_MODULE * dots) / BOARD));
    const n = code.size + QR_QUIET * 2;
    const px = n * m;
    canvas.width = px;
    canvas.height = px;
    canvas.style.width = `${px}px`;
    canvas.style.height = `${px}px`;
    const ctx = canvas.getContext("2d");
    ctx.imageSmoothingEnabled = false;
    ctx.fillStyle = "#fff";
    ctx.fillRect(0, 0, px, px);
    ctx.fillStyle = "#000";
    for (let y = 0; y < code.size; y++) {
      for (let x = 0; x < code.size; x++) {
        if (code.getModule(x, y)) ctx.fillRect((x + QR_QUIET) * m, (y + QR_QUIET) * m, m, m);
      }
    }
    const mode = segs.length === 1 ? segs[0].mode : null;
    const info = {
      text,
      version: code.version,
      modules: code.size,
      dotsPerModule: m,
      mode: mode === q.QrSegment.Mode.ALPHANUMERIC ? "alphanumeric" : "byte",
    };
    canvas.setAttribute("data-qr", `version ${info.version} modules ${info.modules} dots ${m} ${info.mode}`);
    return info;
  }

  function loadImage(url) {
    return new Promise((resolve, reject) => {
      const img = new Image();
      img.onload = () => resolve(img);
      img.onerror = () => reject(new Error("photo did not load"));
      img.src = url;
    });
  }

  // A photo in 1-bit at the machine's own dots, dithered by the method the
  // sender chose (dither.js), Atkinson when none is named.
  async function drawPhoto(el, url, width, sheet) {
    const img = await loadImage(url);
    const w = Math.max(1, Math.round(width));
    const h = Math.max(1, Math.round((img.naturalHeight * w) / img.naturalWidth));
    const c = document.createElement("canvas");
    c.width = w;
    c.height = h;
    const ctx = c.getContext("2d", { willReadFrequently: true });
    ctx.fillStyle = "#fff";
    ctx.fillRect(0, 0, w, h);
    ctx.drawImage(img, 0, 0, w, h);
    const px = ctx.getImageData(0, 0, w, h);
    const d = px.data;
    const lum = new Float64Array(w * h);
    for (let i = 0; i < w * h; i++) lum[i] = 0.2126 * d[i * 4] + 0.7152 * d[i * 4 + 1] + 0.0722 * d[i * 4 + 2];
    const method = el.getAttribute("data-dither") || window.facsimileDither.LEGACY;
    const dots = window.facsimileDither.dither(lum, w, h, method, {
      levels: el.hasAttribute("data-levels"),
      contrast: el.hasAttribute("data-contrast"),
    });
    for (let i = 0; i < w * h; i++) {
      d[i * 4] = d[i * 4 + 1] = d[i * 4 + 2] = dots[i] ? 0 : 255;
      d[i * 4 + 3] = 255;
    }
    c.setAttribute("data-dither", method);
    ctx.putImageData(px, 0, 0);
    c.className = "photo";
    c.style.width = `${w}px`;
    c.style.height = `${h}px`;
    el.replaceWith(c);
    // Full width: the photo spans the sheet edge to edge, whatever the form
    // nests the message in. Measured with no margin, then pulled left by
    // however far its box sits from the sheet's left edge.
    if (sheet) {
      const inset = c.getBoundingClientRect().left - sheet.getBoundingClientRect().left;
      c.style.marginLeft = `${-inset}px`;
    }
  }

  // The sender's drawing and stickers: a picture with a clear ground, as wide
  // as the sheet and laid over it from its top left corner. A dot at least half
  // covered is black or white, the rest is left as the sheet has it. A sticker's
  // grays are dithered with Bayer's matrix, on the sheet's own dots, by the
  // color at the dot's middle: the soft edge of a line is not a gray.
  // Returns its height in dots.
  async function drawLayer(el, url, dots) {
    const img = await loadImage(url);
    const full = Math.max(1, Math.round((img.naturalHeight * dots) / img.naturalWidth));
    const h = Math.min(MAX_LAYER * dots, full);
    const c = document.createElement("canvas");
    c.width = dots;
    c.height = h;
    const ctx = c.getContext("2d", { willReadFrequently: true });
    ctx.imageSmoothingQuality = "high";
    ctx.drawImage(img, 0, 0, dots, full);
    const px = ctx.getImageData(0, 0, dots, h);
    ctx.clearRect(0, 0, dots, h);
    ctx.imageSmoothingEnabled = false;
    // Off by a tenth of a dot: at 576 the middle is between two pixels of the
    // layer, and this takes the same one in every browser, the apps' too.
    ctx.drawImage(img, -0.1, -0.1, dots, full);
    const middle = ctx.getImageData(0, 0, dots, h).data;
    const d = px.data;
    const luma = (p, i) => 0.2126 * p[i] + 0.7152 * p[i + 1] + 0.0722 * p[i + 2];
    const { BAYER } = window.facsimileDither;
    for (let i = 0; i < d.length; i += 4) {
      const gray = luma(middle, i);
      const x = (i / 4) % dots;
      const y = Math.floor(i / 4 / dots);
      const dithered = middle[i + 3] >= 128 && gray > 16 && gray < 239;
      const ink = dithered ? gray < ((BAYER[(y % 8) * 8 + (x % 8)] + 0.5) / 64) * 255 : luma(d, i) < 128;
      d[i] = d[i + 1] = d[i + 2] = ink ? 0 : 255;
      d[i + 3] = d[i + 3] < 127 ? 0 : 255; // half is 127 or 128
    }
    ctx.putImageData(px, 0, 0);
    c.className = "layer";
    c.style.width = `${dots}px`;
    c.style.height = `${h}px`;
    el.replaceWith(c);
    return h;
  }

  // ---------------------------------------------------------------- render

  // A self send (the transmission's `self`, set by the server) prints the
  // payload alone: the bare sheet, whatever form the payload names.
  function sheetForm(payload, self) {
    if (self) return "bare";
    return payload.form && BUNDLE.forms[payload.form] ? payload.form : "plain";
  }

  function buildSheet(payload, v, self) {
    const tpl = !self && payload.form && BUNDLE.forms[payload.form];
    const frag = document.createElement("template");
    if (tpl) frag.innerHTML = tpl;
    else frag.innerHTML = (self ? BUNDLE.forms._bare : BUNDLE.forms._plain) || "";
    const root = frag.content;

    // h1 is the RE line; everything else is the message.
    let re = "";
    const rest = [];
    for (const node of payload.nodes) {
      if (!re && tpl && node.nodeType === Node.ELEMENT_NODE && node.localName === "h1") {
        re = node.textContent.trim();
        continue;
      }
      rest.push(node);
    }
    while (rest.length && rest[0].nodeType === Node.TEXT_NODE && !rest[0].nodeValue.trim()) rest.shift();
    v.re = re.toUpperCase();
    // The sender's link prints only when the sender asks for a reply.
    if (!payload.checks.has("reply")) v.link = "";
    // The text line may break after the handle, and only there.
    v["link.text"] = v.link.replace(/^(HTTPS:\/\/FACSIMILE\.FYI\/TO\/[^/]+\/)/, "$1\u200b");

    for (const el of root.querySelectorAll("[data-if]")) {
      if (!v[el.getAttribute("data-if")]) el.remove();
    }
    for (const el of root.querySelectorAll("[data-text]")) el.textContent = fill(el.getAttribute("data-text"), v);
    for (const el of root.querySelectorAll("[data-check]")) {
      el.classList.toggle("on", payload.checks.has(el.getAttribute("data-check")));
    }
    for (const el of root.querySelectorAll('[data-slot="re"]')) el.textContent = v.re;
    for (const el of root.querySelectorAll('[data-slot="message"]')) el.append(...rest);
    return root;
  }

  // An article with no form and no text or image: not drawn, and not a page.
  function isEmpty(article) {
    const hasInk = (n) => n.textContent.trim() || n.localName === "img" || n.querySelector?.("img");
    return !article.form && !article.nodes.some(hasInk);
  }

  // The header over an attached fax: the transmission's TTI line and a label.
  function buildHeader(v, label) {
    v.attached = label;
    const frag = document.createElement("template");
    frag.innerHTML = BUNDLE.forms._attached;
    for (const el of frag.content.querySelectorAll("[data-text]")) {
      el.textContent = fill(el.getAttribute("data-text"), v);
    }
    return frag.content;
  }

  // What to draw, top to bottom, as { form, root, v }: the sender's own sheet,
  // then each attached fax under its header
  // (docs/plans/2026-12-29-forward-and-resend.md, "The payload, exactly").
  // With faxes attached the pages are counted here: one for the cover and one
  // for each fax, less the empty ones.
  function planSheets(t, payload) {
    const self = t.self === true;
    const own = (v) => ({ form: sheetForm(payload, self), root: buildSheet(payload, v, self), v });
    const articles = [payload, ...payload.attached];
    const drawn = articles.filter((a) => !isEmpty(a));
    if (articles.length === 1 || drawn.length === 0) return [own(values(t))];

    const sheets = [];
    drawn.forEach((a, i) => {
      const v = values({ ...t, page: i + 1, pages: drawn.length });
      if (a === payload) {
        sheets.push(own(v));
        return;
      }
      // Who forwarded it: the sender of this transmission, or for one that was
      // attached already, the sender of the fax it was attached to. Never a
      // name the payload gives for the sender of this one.
      if (!self) {
        const n = articles.indexOf(a);
        const by = n === 1 ? v["from.name"] : String(articles[n - 1].from.name || "").toUpperCase();
        const label = a.kind === "again" ? "SENT AGAIN" : by ? `FORWARDED BY ${by}` : "FORWARDED";
        sheets.push({ form: "attached", root: buildHeader(v, label), v });
      }
      // Its own count, as it printed: itself and the faxes attached to it.
      const was = values({ from: a.from, to: a.to, date: a.date, ref: a.ref, pages: drawn.length - i });
      sheets.push({ form: sheetForm(a, a.self), root: buildSheet(a, was, a.self), v: was });
    });
    return sheets;
  }

  // Draws one sheet into its element and fixes its height to whole dots, so
  // the next one starts on a whole dot.
  async function drawSheet(sheet, { form, root, v }, dots, photos, pixel) {
    const d = dots / BOARD;
    sheet.className = "mono";
    sheet.setAttribute("data-form", form);
    sheet.style.height = "";
    sheet.replaceChildren(root);

    const fits = [];
    for (const el of Array.from(sheet.querySelectorAll("[data-fit]"))) fits.push(await drawFit(el, v, d));
    let tti = null;
    for (const el of Array.from(sheet.querySelectorAll(".tti"))) tti = fitTti(el, v, pixel.tti);
    for (const c of sheet.querySelectorAll("canvas.chart")) drawChart(c, dots);
    for (const c of sheet.querySelectorAll("canvas.icons")) drawIcons(c, dots);
    let qr = null;
    // A form may name its own QR target in data-qr-text; the link text under
    // it still prints the sender's link (13 Gift tag).
    for (const c of Array.from(sheet.querySelectorAll("canvas.qr"))) {
      qr = drawQr(c, v.link ? c.getAttribute("data-qr-text") || v.link : null, dots);
    }
    // Out of the message first, so its box is laid out as with no drawing.
    const layers = Array.from(sheet.querySelectorAll("img[data-layer]"));
    for (const img of layers) img.remove();
    for (const img of Array.from(sheet.querySelectorAll("img[data-photo]"))) {
      const url = photos[Number(img.getAttribute("data-photo"))];
      // A photo is as wide as the sheet: one dot of the photo per dot of the
      // machine, edge to edge, outside the sheet's side padding.
      try {
        await drawPhoto(img, url, dots, sheet);
      } catch {
        img.remove();
      }
    }

    snapPixelText(sheet);
    // The tag's frame fills its box, so it is drawn once the box is laid out.
    for (const c of sheet.querySelectorAll("canvas.tag-frame")) drawTag(c, dots);

    let height = Math.ceil(sheet.getBoundingClientRect().height);
    // One drawing a sheet, over everything on it. One that runs past the end
    // of the sheet makes it longer.
    if (layers.length) {
      sheet.append(layers[0]);
      try {
        const url = photos[Number(layers[0].getAttribute("data-photo"))];
        height = Math.max(height, await drawLayer(layers[0], url, dots));
      } catch {
        layers[0].remove();
      }
    }
    sheet.style.height = `${height}px`;
    return { height, fits: fits.filter(Boolean), tti, qr };
  }

  async function render(transmission, options) {
    const opts = options || {};
    const dots = Math.round(Number(opts.dots) || 384);
    if (!(dots >= 32 && dots <= 4096)) throw new RangeError("dots must be between 32 and 4096");
    const photos = Array.isArray(opts.photos) ? opts.photos : [];
    const t = transmission || {};
    const html = document.documentElement;
    html.style.setProperty("--d", `${dots / BOARD}px`);
    html.style.setProperty("--dots", `${dots}px`);

    const pixel = pixelSizes(dots);
    for (const [role, px] of Object.entries(pixel)) html.style.setProperty(`--px-${role}-size`, `${px}px`);
    html.style.setProperty("--px-value-weight", String(VALUE_WEIGHT));
    const loads = [document.fonts.load('700 100px "Roboto Flex"')];
    for (const w of [400, 500, 700]) loads.push(document.fonts.load(`${w} ${pixel.text}px "Integer Roboto Flex"`));
    loads.push(document.fonts.load(`400 ${pixel.tti}px "Integer Roboto Flex Compact"`));
    await Promise.all(loads);
    await document.fonts.ready;

    // Every sheet's element has the id `sheet`: a form's stylesheet selects
    // all of them by it, and getElementById gives the first, which is the only
    // one when nothing is attached. Those of an earlier render go first.
    let sheet = document.getElementById("sheet");
    while (sheet.nextElementSibling?.id === "sheet") sheet.nextElementSibling.remove();
    const drawn = [];
    for (const plan of planSheets(t, sanitize(t.html, photos.length))) {
      if (drawn.length) {
        const next = document.createElement("div");
        next.id = "sheet";
        sheet.after(next);
        sheet = next;
        // Laid out at the top of the page, as it is alone, then put in its
        // place: WebKit measures text a little differently further down, and
        // half a dot then went the other way in snapPixelText.
        sheet.style.position = "absolute";
        sheet.style.top = "0";
      }
      drawn.push(await drawSheet(sheet, plan, dots, photos, pixel));
      sheet.style.position = "";
      sheet.style.top = "";
    }

    const height = drawn.reduce((sum, s) => sum + s.height, 0);
    html.style.height = `${height}px`;
    document.body.style.height = `${height}px`;
    const result = { width: dots, height };
    window.facsimile.last = {
      result,
      fits: drawn.flatMap((s) => s.fits),
      qr: drawn.find((s) => s.qr)?.qr ?? null,
      pixel,
      tti: drawn.find((s) => s.tti)?.tti ?? null,
    };
    const handler = window.webkit?.messageHandlers?.facsimile;
    if (handler) handler.postMessage(result);
    if (window.parent !== window)
      window.parent.postMessage({ facsimile: result, fits: window.facsimile.last.fits }, "*");
    return result;
  }

  window.facsimile = { render, sanitize, fit: solveFit, pixelSize, pixelSizes, formatNumber, formatLink, version: 1 };

  // Development: index.html?sample=standard&dots=576 renders a built-in sample.
  const q = new URLSearchParams(location.search);
  if (q.has("sample") && window.facsimileSamples) {
    const s = window.facsimileSamples[q.get("sample")];
    if (s) {
      render(s.transmission, { dots: Number(q.get("dots")) || 384, photos: s.photos || [] }).then(
        () => document.documentElement.setAttribute("data-rendered", "1"),
        (e) => document.documentElement.setAttribute("data-error", String(e)),
      );
    }
  }
})();
