// Filters a fax payload to the allowlist in allow.json (the plan's "What a
// payload may contain"). Uses HTMLRewriter, which tokenizes as a browser does.
// Everything not listed is removed: elements in `dropWithContent` with their
// content, other unknown elements keeping their text, every attribute except
// data-form and data-checks on the first article, class names from the
// published list, img src of the form photo:N with N below the photo count,
// and on an img, data-dither naming a method in the list and the empty flags
// data-levels, data-contrast and data-layer.
// Comments, doctypes and processing instructions are removed.
//
// A later article is an attached fax when it is not inside another and its
// data-attached is in the list (docs/plans/2026-12-29-forward-and-resend.md,
// "The payload, exactly"). It keeps data-form, data-checks and the attributes
// of `attached`, each only when it matches its pattern, and a p directly in it
// keeps data-fallback. Any other later article, or one past `maxArticles`, is
// removed and its content kept.
//
// The renderer filters again with DOMParser and rebuilds the nodes it keeps,
// so this pass does not have to produce a canonical tree; it has to leave no
// script, handler, style or URL behind.
import allow from "./allow.json";

const ELEMENTS = new Set(allow.elements);
const DROP = new Set(allow.dropWithContent);
const CLASSES = new Set(allow.classes);
const NAME = new RegExp(allow.namePattern);
const PHOTO = new RegExp(allow.photoPattern);
const DITHER = new Set(allow.dither);
// A photo's dithering options, each present or absent.
const FLAGS = ["data-levels", "data-contrast"];
// Marks an img as the drawing laid over the sheet it is in.
const LAYER = "data-layer";
// An attached article's attributes, in the order they are written back.
const ATTACHED = Object.entries(allow.attached).map(([name, pattern]) => [name, new RegExp(pattern, "u")] as const);
const HTML_NS = "http://www.w3.org/1999/xhtml";

export const MAX_BYTES = allow.maxBytes;

// HTMLRewriter gives and takes an attribute as it is written in the source, so
// a value is decoded to be checked and encoded again to be written. Only the
// references an encoder needs are known; any other stays as its own text.
const ENTITIES = new Map(Object.entries({ amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: "\u00a0" }));

function decode(value: string): string {
  return value.replace(/&(?:#([0-9]{1,7})|#x([0-9a-f]{1,6})|([a-z]+));/gi, (all, dec, hex, name) => {
    if (name) return ENTITIES.get(name) ?? all;
    const n = dec ? Number(dec) : Number.parseInt(hex, 16);
    return n === 0 || n > 0x10ffff || (n >= 0xd800 && n <= 0xdfff) ? "\ufffd" : String.fromCodePoint(n);
  });
}

const encode = (value: string) =>
  value.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

// The bytes of each article in what sanitize() returned, for the limit on
// each. Anything outside the attached articles counts with the one before it,
// so the parts add up to the whole. No text or attribute in the output can
// hold the tag this splits at.
export function articleBytes(html: string): number[] {
  return html.split(/(?=<article data-attached=")/i).map((part) => new TextEncoder().encode(part).length);
}

export async function sanitize(html: string, photoCount: number): Promise<string> {
  let articles = 0;
  // The article now open, and whether the element at hand is a p directly in it.
  let open: "first" | "attached" | null = null;
  let direct = false;
  // Doctypes cannot be removed from a DocumentHandler; strip them first.
  const input = html.replace(/<!doctype[^>]*>/gi, "");
  const rewriter = new HTMLRewriter()
    .onDocument({
      comments(c) {
        c.remove();
      },
    })
    // Runs before the next handler, which takes the attribute off.
    .on("article > p[data-fallback]", {
      element() {
        direct = open === "attached";
      },
    })
    .on("*", {
      element(el) {
        const fallback = direct;
        direct = false;
        const tag = el.tagName.toLowerCase();
        if (DROP.has(tag) || el.namespaceURI !== HTML_NS) {
          el.remove();
          return;
        }
        const attached =
          tag === "article" && articles > 0 && articles < allow.maxArticles && open === null
            ? ATTACHED.flatMap(([name, pattern]) => {
                const value = el.hasAttribute(name) ? decode(el.getAttribute(name) ?? "") : null;
                return value !== null && pattern.test(value) ? [[name, value] as const] : [];
              })
            : [];
        const isAttached = attached[0]?.[0] === "data-attached";
        if (!ELEMENTS.has(tag) || (tag === "article" && articles > 0 && !isAttached)) {
          el.removeAndKeepContent();
          return;
        }
        const names = [...el.attributes].map((a) => String(a[0]));
        const get = (n: string) => el.getAttribute(n) ?? "";
        const form = get("data-form");
        const checks = get("data-checks");
        const src = get("src");
        const dither = get("data-dither");
        const flags = FLAGS.filter((f) => el.hasAttribute(f));
        const layer = el.hasAttribute(LAYER);
        const classes = get("class")
          .split(/\s+/)
          .filter((c) => CLASSES.has(c));
        for (const n of names) el.removeAttribute(n);

        if (tag === "img") {
          const m = PHOTO.exec(src);
          if (!m || Number(m[1]) >= photoCount) {
            el.remove();
            return;
          }
          el.setAttribute("src", `photo:${Number(m[1])}`);
          if (DITHER.has(dither)) el.setAttribute("data-dither", dither);
          for (const f of flags) el.setAttribute(f, "");
          if (layer) el.setAttribute(LAYER, "");
          return;
        }
        if (tag === "article") {
          articles += 1;
          open = isAttached ? "attached" : "first";
          el.onEndTag(() => {
            open = null;
          });
          if (isAttached) el.setAttribute("data-attached", attached[0]?.[1] ?? "");
          if (NAME.test(form)) el.setAttribute("data-form", form);
          const on = checks
            .split(/\s+/)
            .filter((c) => NAME.test(c))
            .slice(0, allow.maxChecks);
          if (on.length) el.setAttribute("data-checks", on.join(" "));
          for (const [name, value] of attached.slice(1)) el.setAttribute(name, encode(value));
          if (isAttached) return;
        }
        if (fallback) el.setAttribute("data-fallback", "");
        if (classes.length) el.setAttribute("class", [...new Set(classes)].join(" "));
      },
    });
  return rewriter.transform(new Response(input)).text();
}
