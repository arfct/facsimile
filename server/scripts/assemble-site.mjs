#!/usr/bin/env node
// Builds .assets/, the folder the Worker serves as static files: everything in
// public/ (fonts, forms, the renderer) with the product site from ../site laid
// over it, the CrossPoint plugin from ../crosspoint/plugin as crosspoint/, the
// Raspberry Pi client's installer and files from ../pi as pi/, and the fax
// line sound demo from ../tools/fax-line as fax-line/.
// Nothing is transformed; site/ stays the source, with no build step
// of its own. Wrangler runs this before `dev` and `deploy` (build.command in
// wrangler.jsonc) and vitest.config.ts runs it before the tests.
//
//   node scripts/assemble-site.mjs

import { cpSync, existsSync, mkdirSync, readdirSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const server = join(dirname(fileURLToPath(import.meta.url)), "..");
const out = join(server, ".assets");
const publicDir = join(server, "public");
const site = join(server, "..", "site");
const plugin = join(server, "..", "crosspoint", "plugin");
const pi = join(server, "..", "pi");
// What `curl -fsSL https://facsimile.fyi/pi/install.sh | sh` fetches.
const piFiles = ["install.sh", "facsimile_pi.py", "facsimile-pi.service"];
const faxLine = join(server, "..", "tools", "fax-line");
const faxLineFiles = ["index.html", "fax.js"];

// A site file with the name of something in public/ would replace it silently.
const taken = new Set(readdirSync(publicDir));
// The plugin's crosspoint/, the Pi client's pi/ and the demo's fax-line/ are
// taken too.
const clash = [...readdirSync(site), "crosspoint", "pi", "fax-line"].filter((name) => taken.has(name));
for (const name of ["crosspoint", "pi", "fax-line"]) if (readdirSync(site).includes(name)) clash.push(name);
if (clash.length > 0) {
  console.error(`assemble-site: used by more than one of site/, server/public/ and the plugin: ${clash.join(", ")}`);
  process.exit(1);
}

// Emptied rather than removed, so a running `wrangler dev` keeps its watch.
mkdirSync(out, { recursive: true });
for (const name of readdirSync(out)) rmSync(join(out, name), { recursive: true, force: true });
const real = (src) => !src.endsWith(".DS_Store");
cpSync(publicDir, out, { recursive: true, filter: real });
cpSync(site, out, { recursive: true, filter: real });
cpSync(plugin, join(out, "crosspoint"), { recursive: true, filter: real });
mkdirSync(join(out, "pi"));
for (const name of piFiles) cpSync(join(pi, name), join(out, "pi", name));
mkdirSync(join(out, "fax-line"));
for (const name of faxLineFiles) cpSync(join(faxLine, name), join(out, "fax-line", name));
if (!existsSync(join(out, "index.html")) || !existsSync(join(out, "_headers"))) {
  console.error("assemble-site: site/index.html or site/_headers is missing");
  process.exit(1);
}
