// What facsimile.fyi answers for links to a person without the app: the page
// at /to/<handle>/<name>, and the two files that let the apps open those
// links (Universal Links and Android App Links). See "The server" in
// docs/plans/2026-12-12-deep-links.md.

// The same response headers site/_headers sets on the static pages, since
// these responses are made here and not by the static files.
// test/links.test.ts checks they match.
export const SITE_HEADERS: Record<string, string> = {
  "content-security-policy":
    "default-src 'none'; img-src 'self'; style-src 'self'; font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "referrer-policy": "strict-origin-when-cross-origin",
  "x-content-type-options": "nosniff",
  "permissions-policy": "camera=(), microphone=(), geolocation=(), interest-cohort=()",
};

export const APPLE_APP_SITE_ASSOCIATION = {
  applinks: {
    details: [
      {
        appIDs: ["TVA9Z8LD95.com.artifact.facsimile"],
        components: [{ "/": "/to/*", caseSensitive: false }],
      },
    ],
  },
};

// The debug keystore's SHA-256 only. The Play app signing key and the upload
// key go here too once they are read from the Play Console (issue #22);
// until then App Links verify for debug builds only.
export const ASSET_LINKS = [
  {
    relation: ["delegate_permission/common.handle_all_urls"],
    target: {
      namespace: "android_app",
      package_name: "com.artifact.facsimile",
      sha256_cert_fingerprints: [
        // debug: ~/.android/debug.keystore, alias androiddebugkey
        "42:C1:CE:64:14:3F:08:D5:3C:F4:8B:72:A1:85:08:4E:AA:1A:21:1C:74:3A:F2:76:E1:E0:CB:0C:65:0F:C8:1A",
      ],
    },
  },
];

export function wellKnown(body: unknown): Response {
  return new Response(JSON.stringify(body), {
    headers: { "content-type": "application/json", "cache-control": "public, max-age=3600" },
  });
}

const escapeHtml = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c] as string);

// The name segment of a link: percent-decoded, control characters removed,
// trimmed and upper case. Empty when it is missing, malformed or over 32
// characters, the limit a station's name has.
export function linkName(segment: string | undefined): string {
  if (!segment) return "";
  let s: string;
  try {
    s = decodeURIComponent(segment);
  } catch {
    return "";
  }
  // biome-ignore lint/suspicious/noControlCharactersInRegex: control characters are what this removes
  s = s.replace(/[\u0000-\u001f\u007f]/g, "").trim();
  if ([...s].length > 32) return "";
  return s.toUpperCase();
}

// The page for a link to a person. It depends on the name only: the handle is
// never looked up, so the page is the same whether it exists or not.
export function personPage(name: string): Response {
  const who = name ? escapeHtml(name) : "Someone";
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Fax ${who} · Facsimile</title>
<meta name="description" content="A link to fax someone with Facsimile.">
<meta name="theme-color" content="#ffffff" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#000000" media="(prefers-color-scheme: dark)">
<meta name="robots" content="noindex">
<meta name="referrer" content="no-referrer">
<link rel="icon" href="/favicon.png" type="image/png">
<link rel="apple-touch-icon" href="/img/icon.png">
<link rel="stylesheet" href="/style.css">
</head>
<body>
<svg class="defs" aria-hidden="true" focusable="false">
  <filter id="rough" x="-2%" y="-10%" width="104%" height="120%">
    <feTurbulence type="fractalNoise" baseFrequency="0.09 0.5" numOctaves="2" seed="384" result="noise"/>
    <feDisplacementMap in="SourceGraphic" in2="noise" scale="3.5" xChannelSelector="R" yChannelSelector="G"/>
    <feComponentTransfer><feFuncA type="discrete" tableValues="0 1"/></feComponentTransfer>
  </filter>
</svg>
<p class="tti" aria-hidden="true"><span>FROM: FACSIMILE.FYI</span> <span class="wide">TO: ${who}</span> <span>P.01/01</span></p>

<header class="top">
  <a class="mark" href="/">Facsimile</a>
  <nav>
    <a href="/">Home</a>
  </nav>
</header>

<main class="doc">
<span class="stamp small" aria-hidden="true">Reply</span>
<p class="updated">Fax</p>
<h1>${who}</h1>
<p>This link adds ${name ? who : "a person"} to Facsimile, an app that sends faxes from one phone to another. The fax prints down their screen on a strip of receipt paper.</p>
<p>Open this link on a phone with Facsimile installed to fax them. Facsimile is not on the App Store or Google Play yet; it is being tested before release.</p>
<p><a href="/" class="quiet">About Facsimile →</a></p>
</main>

<footer>
  <a href="/">Facsimile</a>
  <a href="/privacy">Privacy</a>
  <a href="/terms">Terms</a>
  <a href="/support">Support</a>
  <span class="copyright">© 2026 Artifact</span>
</footer>
<div class="trail" aria-hidden="true"></div>

</body>
</html>
`;
  return new Response(html, {
    headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store", ...SITE_HEADERS },
  });
}
