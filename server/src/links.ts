// What facsimile.fyi answers for links without the app: the page for a person
// at /to/<handle>/<name>, the page for an e-reader's pairing code at
// /r/<code>, the page for the CrossPoint plugin at /crosspoint/, the page for a
// fax in an iMessage at /f/<id>, and the two
// files that let the apps open those links (Universal Links and Android App
// Links). See "The server" in docs/plans/2026-12-12-deep-links.md and
// docs/plans/2026-12-13-reader-pairing.md.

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
        components: [
          { "/": "/to/*", caseSensitive: false },
          { "/": "/r/*", caseSensitive: false },
        ],
      },
    ],
  },
  // Lets iOS offer the passwords and passkeys saved for facsimile.fyi in the
  // app, and save the app's for the site.
  webcredentials: {
    apps: ["TVA9Z8LD95.com.artifact.facsimile"],
  },
};

// handle_all_urls verifies the App Links; get_login_creds shares saved
// passwords and passkeys between facsimile.fyi and the app (Play Console's
// credential sharing). The fingerprints are the ones Play Console's generated
// file lists for this app: the debug keystore's first, then the release
// signing keys Play Console knows.
export const ASSET_LINKS = [
  {
    relation: ["delegate_permission/common.handle_all_urls", "delegate_permission/common.get_login_creds"],
    target: {
      namespace: "android_app",
      package_name: "com.artifact.facsimile",
      sha256_cert_fingerprints: [
        // debug: ~/.android/debug.keystore, alias androiddebugkey
        "42:C1:CE:64:14:3F:08:D5:3C:F4:8B:72:A1:85:08:4E:AA:1A:21:1C:74:3A:F2:76:E1:E0:CB:0C:65:0F:C8:1A",
        "A3:91:B5:D7:E1:8F:B2:47:75:53:F5:59:8D:9D:49:56:E5:15:2B:43:E5:BB:49:FD:9A:B4:7D:B8:74:21:D0:94",
        "A4:30:42:0C:A0:DF:FE:15:72:78:6E:01:AB:4A:57:90:F6:EA:48:B0:08:21:AA:BD:17:6C:8E:8F:A3:E0:03:C9",
        "93:D8:17:C7:C5:21:A8:E9:DF:09:87:D6:4E:4C:1C:FF:4D:6A:17:3E:07:A8:CA:59:BF:37:8B:50:FA:B9:D1:3C",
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
// characters, the limit a machine's name has.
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

// A page in the site's style: the transmission line, the header, a stamp, the
// heading, the body and the footer. Every value is HTML already.
function page(o: {
  title: string;
  description: string;
  to: string;
  stamp: string;
  kicker: string;
  h1: string;
  body: string;
  // A script of the site's own, which may ask this origin and frame it.
  script?: string;
}): Response {
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${o.title} · Facsimile</title>
<meta name="description" content="${o.description}">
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
<p class="tti" aria-hidden="true"><span>FROM: FACSIMILE.FYI</span> <span class="wide">TO: ${o.to}</span> <span>P.01/01</span></p>

<header class="top">
  <div class="logo">
    <a class="eyebrow" href="https://artifact.com/" aria-label="Artifact"><svg aria-hidden="true" viewBox="0 0 90 13" fill="currentColor" shape-rendering="crispEdges"><path d="M5 0h2v1h-2zM14 0h8v1h-8zM25 0h10v1h-10zM38 0h2v1h-2zM44 0h9v1h-9zM59 0h2v1h-2zM71 0h5v1h-5zM80 0h10v1h-10zM5 1h2v1h-2zM14 1h9v1h-9zM25 1h10v1h-10zM38 1h2v1h-2zM44 1h9v1h-9zM59 1h2v1h-2zM70 1h7v1h-7zM80 1h10v1h-10zM4 2h4v1h-4zM14 2h2v1h-2zM21 2h3v1h-3zM29 2h2v1h-2zM38 2h2v1h-2zM44 2h2v1h-2zM58 2h4v1h-4zM69 2h3v1h-3zM75 2h3v1h-3zM84 2h2v1h-2zM4 3h4v1h-4zM14 3h2v1h-2zM22 3h2v1h-2zM29 3h2v1h-2zM38 3h2v1h-2zM44 3h2v1h-2zM58 3h4v1h-4zM68 3h2v1h-2zM77 3h2v1h-2zM84 3h2v1h-2zM3 4h2v1h-2zM7 4h2v1h-2zM14 4h2v1h-2zM22 4h2v1h-2zM29 4h2v1h-2zM38 4h2v1h-2zM44 4h2v1h-2zM57 4h2v1h-2zM61 4h2v1h-2zM68 4h2v1h-2zM84 4h2v1h-2zM3 5h2v1h-2zM7 5h2v1h-2zM14 5h2v1h-2zM21 5h3v1h-3zM29 5h2v1h-2zM38 5h2v1h-2zM44 5h8v1h-8zM57 5h2v1h-2zM61 5h2v1h-2zM68 5h2v1h-2zM84 5h2v1h-2zM3 6h2v1h-2zM7 6h2v1h-2zM14 6h9v1h-9zM29 6h2v1h-2zM38 6h2v1h-2zM44 6h8v1h-8zM57 6h2v1h-2zM61 6h2v1h-2zM68 6h2v1h-2zM84 6h2v1h-2zM2 7h2v1h-2zM8 7h2v1h-2zM14 7h8v1h-8zM29 7h2v1h-2zM38 7h2v1h-2zM44 7h2v1h-2zM56 7h2v1h-2zM62 7h2v1h-2zM68 7h2v1h-2zM84 7h2v1h-2zM2 8h8v1h-8zM14 8h2v1h-2zM19 8h2v1h-2zM29 8h2v1h-2zM38 8h2v1h-2zM44 8h2v1h-2zM56 8h8v1h-8zM68 8h2v1h-2zM84 8h2v1h-2zM2 9h8v1h-8zM14 9h2v1h-2zM20 9h2v1h-2zM29 9h2v1h-2zM38 9h2v1h-2zM44 9h2v1h-2zM56 9h8v1h-8zM68 9h2v1h-2zM77 9h2v1h-2zM84 9h2v1h-2zM1 10h2v1h-2zM9 10h2v1h-2zM14 10h2v1h-2zM20 10h2v1h-2zM29 10h2v1h-2zM38 10h2v1h-2zM44 10h2v1h-2zM55 10h2v1h-2zM63 10h2v1h-2zM69 10h3v1h-3zM75 10h3v1h-3zM84 10h2v1h-2zM1 11h2v1h-2zM9 11h2v1h-2zM14 11h2v1h-2zM21 11h2v1h-2zM29 11h2v1h-2zM38 11h2v1h-2zM44 11h2v1h-2zM55 11h2v1h-2zM63 11h2v1h-2zM70 11h7v1h-7zM84 11h2v1h-2zM0 12h2v1h-2zM10 12h2v1h-2zM14 12h2v1h-2zM22 12h2v1h-2zM29 12h2v1h-2zM38 12h2v1h-2zM44 12h2v1h-2zM54 12h2v1h-2zM64 12h2v1h-2zM71 12h5v1h-5zM84 12h2v1h-2z"/></svg></a>
    <a class="mark" href="/">Facsimile</a>
  </div>
  <nav>
    <a href="/">Home</a>
  </nav>
</header>

<main class="doc">
<span class="stamp small" aria-hidden="true">${o.stamp}</span>
<p class="updated">${o.kicker}</p>
<h1>${o.h1}</h1>
${o.body}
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
${o.script ? `<script src="${o.script}"></script>` : ""}
</body>
</html>
`;
  const headers = new Headers({
    "content-type": "text/html; charset=utf-8",
    "cache-control": "no-store",
    ...SITE_HEADERS,
  });
  if (o.script) {
    const csp = SITE_HEADERS["content-security-policy"];
    headers.set("content-security-policy", `${csp}; script-src 'self'; connect-src 'self'; frame-src 'self'`);
  }
  return new Response(html, { headers });
}

const APPS = `iOS on <a href="https://testflight.apple.com/join/mpBa86KZ">TestFlight</a> and Android on <a href="https://play.google.com/apps/testing/com.artifact.facsimile">Play Store testing</a>`;

// The page for a link to a person. It depends on the name only: the handle is
// never looked up, so the page is the same whether it exists or not.
export function personPage(name: string): Response {
  const who = name ? escapeHtml(name) : "Someone";
  return page({
    title: `Fax ${who}`,
    description: "A link to fax someone with Facsimile.",
    to: who,
    stamp: "Reply",
    kicker: "Fax",
    h1: who,
    body: `<p>This link adds ${name ? who : "a person"} to Facsimile, an app that sends faxes from one phone to another. The fax prints down their screen on a strip of receipt paper.</p>
<p>Open this link on a phone with Facsimile installed to fax them. Facsimile is for ${APPS}.</p>`,
  });
}

// The page an e-reader's QR code opens on a phone without the app. The code
// is never looked up: it is shown as XXXX-XXXX when it is well formed, and
// the page is otherwise the same.
export function readerPairPage(code: string | null): Response {
  const shown = code ? `${code.slice(0, 4)}-${code.slice(4)}` : null;
  return page({
    title: "Pair an e-reader",
    description: "A code to pair a CrossPoint e-reader with a Facsimile machine.",
    to: "E-READER",
    stamp: "Pair",
    kicker: "E-reader",
    h1: shown ?? "Pair an e-reader",
    body: `<p>This code pairs a CrossPoint e-reader with a Facsimile machine, so the reader shows the newest fax the machine received each time it goes to sleep.</p>
<p>Scan the code on the reader with the phone that is the machine, with Facsimile installed. Or open Facsimile on that phone, go to FAX NUMBER, ADD MACHINE, ADD CROSSPOINT E-READER and type ${shown ? `<strong>${shown}</strong>` : "the code the reader shows"} under CODE. The code works for 10 minutes.</p>`,
  });
}

// The page for a fax in an iMessage, where the app is not installed. It is
// the same for every fax: site/message-fax.js reads the secret after the #,
// fetches the fax with it and draws it with the renderer, in the frame.
export function messageFaxPage(): Response {
  return page({
    title: "A fax for you",
    description: "A fax sent in a message with Facsimile.",
    to: "YOU",
    stamp: "Fax",
    kicker: "Fax",
    h1: "A fax for you",
    body: `<p data-fax-note role="status">Receiving the fax.</p>
<noscript><p>This page needs JavaScript to draw the fax.</p></noscript>
<iframe class="fax" data-fax title="The fax" src="/render/" hidden></iframe>
<p>Sent with Facsimile, an app that sends faxes from one phone to another. To print it, open the message on an iPhone with Facsimile installed and press PRINT. Facsimile is for ${APPS}.</p>`,
    script: "/message-fax.js",
  });
}

// The page for the CrossPoint plugin's files at /crosspoint/, which are
// served from crosspoint/plugin/ as static files beside it.
export function pluginPage(): Response {
  return page({
    title: "CrossPoint plugin",
    description: "The Facsimile plugin for CrossPoint e-readers.",
    to: "E-READER",
    stamp: "Plugin",
    kicker: "E-reader",
    h1: "CrossPoint plugin",
    body: `<p>This plugin puts the newest fax a Facsimile machine received on a CrossPoint e-reader's sleep screen.</p>
<ol>
<li>Download <a href="/crosspoint/device.json">device.json</a> and <a href="/crosspoint/README.md">README.md</a>.</li>
<li>Copy them to the reader's SD card, into a folder <code>/plugins/facsimile/</code>, over USB or through the reader's File Transfer web page.</li>
<li>On the reader, turn on Settings &gt; Connectivity &gt; Plugins and set Settings &gt; Display &gt; Sleep Screen to Custom.</li>
<li>Open Home &gt; Plugins &gt; Facsimile on the reader and scan the code it shows with the machine's phone.</li>
</ol>`,
  });
}
