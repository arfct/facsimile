// What facsimile.fyi answers for links without the app: the page for a person
// at /to/<handle>/<name>, the page for an e-reader's pairing code at
// /r/<code>, the page for the CrossPoint plugin at /crosspoint/, and the two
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
    <a class="eyebrow" href="https://artifact.com/" aria-label="Artifact"><svg aria-hidden="true" viewBox="-0.5 -4.5 1055.1 159" fill="currentColor" stroke="currentColor" stroke-width="9"><path d="M31.2 98.8V91.6H104.4V98.8H31.2ZM63.6 2H71.8L131.2 148H122.4L67.6 11.8L12.6 148H4L63.6 2Z"/><path d="M201.756 79.2L210.756 79L257.356 148H247.956L201.756 79.2ZM159.556 81.6V148H151.556V2H205.956C215.156 2 223.223 3.46666 230.156 6.4C237.223 9.33333 242.69 13.8 246.556 19.8C250.423 25.6667 252.356 33 252.356 41.8C252.356 50.4667 250.423 57.8 246.556 63.8C242.69 69.6667 237.223 74.1333 230.156 77.2C223.223 80.1333 215.156 81.6 205.956 81.6H159.556ZM205.756 9.2H159.556V74.4H205.756C217.756 74.4 227.156 71.7333 233.956 66.4C240.89 60.9333 244.356 52.7333 244.356 41.8C244.356 30.8667 240.89 22.7333 233.956 17.4C227.156 11.9333 217.756 9.2 205.756 9.2Z" transform="translate(16 0)"/><path d="M385.827 9.4H328.627V148H320.427V9.4H263.227V2H385.827V9.4Z" transform="translate(32 0)"/><path d="M412.397 2V148H404.197V2H412.397Z" transform="translate(48 0)"/><path d="M471.413 148H463.212V2H555.413V9.4H471.413V69.8H545.013V77.2H471.413V148Z" transform="translate(64 0)"/><path d="M583.036 98.8V91.6H656.236V98.8H583.036ZM615.436 2H623.636L683.036 148H674.236L619.436 11.8L564.436 148H555.836L615.436 2Z" transform="translate(80 0)"/><path d="M690.891 75C690.891 63.8 692.491 53.6667 695.691 44.6C698.891 35.4 703.424 27.4667 709.291 20.8C715.157 14.1333 722.024 8.99999 729.891 5.39999C737.757 1.79999 746.291 -1.90735e-06 755.491 -1.90735e-06C764.291 -1.90735e-06 772.224 1.53333 779.291 4.6C786.491 7.66667 792.624 12.1333 797.691 18C802.757 23.7333 806.491 30.7333 808.891 39H800.291C796.957 29.1333 791.424 21.4667 783.691 16C776.091 10.4 766.624 7.6 755.291 7.6C744.224 7.6 734.491 10.5333 726.091 16.4C717.691 22.1333 711.091 30.0667 706.291 40.2C701.624 50.3333 699.291 61.9333 699.291 75C699.291 88.0667 701.624 99.6667 706.291 109.8C711.091 119.933 717.691 127.933 726.091 133.8C734.491 139.533 744.224 142.4 755.291 142.4C766.624 142.4 776.091 139.667 783.691 134.2C791.424 128.6 796.957 120.867 800.291 111H808.891C806.491 119.133 802.757 126.133 797.691 132C792.624 137.867 786.491 142.333 779.291 145.4C772.224 148.467 764.291 150 755.491 150C746.291 150 737.757 148.2 729.891 144.6C722.024 141 715.157 135.867 709.291 129.2C703.424 122.533 698.891 114.667 695.691 105.6C692.491 96.4 690.891 86.2 690.891 75Z" transform="translate(96 0)"/><path d="M938.053 9.4H880.853V148H872.653V9.4H815.453V2H938.053V9.4Z" transform="translate(112 0)"/></svg></a>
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

</body>
</html>
`;
  return new Response(html, {
    headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store", ...SITE_HEADERS },
  });
}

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
<p>Open this link on a phone with Facsimile installed to fax them. Facsimile is for iOS on <a href="https://testflight.apple.com/join/mpBa86KZ">TestFlight</a> and Android on <a href="https://play.google.com/apps/testing/com.artifact.facsimile">Play Store testing</a>.</p>`,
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
