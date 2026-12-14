// Filters a fax payload to the allowlist in allow.json (the plan's "What a
// payload may contain"). Uses HTMLRewriter, which tokenizes as a browser does.
// Everything not listed is removed: elements in `dropWithContent` with their
// content, other unknown elements keeping their text, every attribute except
// data-form and data-checks on the first article, class names from the
// published list, img src of the form photo:N with N below the photo count,
// and on an img, data-dither naming a method in the list and the empty flags
// data-levels, data-contrast and data-standard.
// Comments, doctypes and processing instructions are removed.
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
const FLAGS = ["data-levels", "data-contrast", "data-standard"];
const HTML_NS = "http://www.w3.org/1999/xhtml";

export const MAX_BYTES = allow.maxBytes;

export async function sanitize(html: string, photoCount: number): Promise<string> {
  let seenArticle = false;
  // Doctypes cannot be removed from a DocumentHandler; strip them first.
  const input = html.replace(/<!doctype[^>]*>/gi, "");
  const rewriter = new HTMLRewriter()
    .onDocument({
      comments(c) {
        c.remove();
      },
    })
    .on("*", {
      element(el) {
        const tag = el.tagName.toLowerCase();
        if (DROP.has(tag) || el.namespaceURI !== HTML_NS) {
          el.remove();
          return;
        }
        if (!ELEMENTS.has(tag) || (tag === "article" && seenArticle)) {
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
          return;
        }
        if (tag === "article") {
          seenArticle = true;
          if (NAME.test(form)) el.setAttribute("data-form", form);
          const on = checks
            .split(/\s+/)
            .filter((c) => NAME.test(c))
            .slice(0, allow.maxChecks);
          if (on.length) el.setAttribute("data-checks", on.join(" "));
        }
        if (classes.length) el.setAttribute("class", [...new Set(classes)].join(" "));
      },
    });
  return rewriter.transform(new Response(input)).text();
}
