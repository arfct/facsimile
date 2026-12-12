#!/usr/bin/env node
// Builds .assets/, the folder the Worker serves as static files: everything in
// public/ (fonts, forms, the renderer) with the product site from ../site laid
// over it. Nothing is transformed; site/ stays the source, with no build step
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

// A site file with the name of something in public/ would replace it silently.
const taken = new Set(readdirSync(publicDir));
const clash = readdirSync(site).filter((name) => taken.has(name));
if (clash.length > 0) {
  console.error(`assemble-site: in both site/ and server/public/: ${clash.join(", ")}`);
  process.exit(1);
}

// Emptied rather than removed, so a running `wrangler dev` keeps its watch.
mkdirSync(out, { recursive: true });
for (const name of readdirSync(out)) rmSync(join(out, name), { recursive: true, force: true });
const real = (src) => !src.endsWith(".DS_Store");
cpSync(publicDir, out, { recursive: true, filter: real });
cpSync(site, out, { recursive: true, filter: real });
if (!existsSync(join(out, "index.html")) || !existsSync(join(out, "_headers"))) {
  console.error("assemble-site: site/index.html or site/_headers is missing");
  process.exit(1);
}
