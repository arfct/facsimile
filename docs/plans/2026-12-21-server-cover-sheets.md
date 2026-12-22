# Cover sheets from the server

Nicholas, in #a-facsimile on Discord: "please make a plan for moving the cover
sheets to the server so they can be updated without a new build every time."

The server publishes the renderer (page, scripts, forms) as a versioned
package with a manifest that lists every file's hash and every form the
pickers offer. The apps download a new package when there is one, check it,
and draw from it; the copy in the app bundle stays as the package used before
the first download and whenever a download is missing or bad. A new or changed
form then reaches the pickers and the receivers with the next server deploy.

## What Facsimile has

Line numbers are those of `origin/main` at `4e2a626` (PR #150, the gift tag).

- **The renderer is one folder.** `server/public` holds `render/` (page,
  `render.js`, `bundle.js`, `dither.js`, `qrcodegen.js`), `forms/` (one
  `<template>` and one stylesheet per form) and `fonts/`: 2.2 MB on disk, of
  which `fonts/` is 1.9 MB. `scripts/build-forms.mjs` copies the templates
  and `src/allow.json` into `bundle.js` because the page "cannot fetch() the
  form templates" from a file:// URL (`build-forms.mjs:4-8`). The page links
  each form's stylesheet by name (`render/index.html:9-21`) and the build
  check fails if one is missing (`build-forms.mjs:31-34`).
- **A form is not only data.** PR #150 added `forms/gift.html` and
  `gift.css`, and also 197 lines of `render.js` (`drawTag`, `drawIcons`, the
  icon bitmaps, `data-qr-text`; `render.js:528-726`, `render.js:896-903`). A
  new form can need renderer code, so shipping templates alone would not have
  shipped the gift tag.
- **The server serves it as static files** from the assets binding
  (`server/src/index.ts:2-3`, `wrangler.jsonc:23-37`), with the page's own CSP
  in a meta tag (`site/_headers`, `/render/*`). It deploys on every green push
  to main (`.github/workflows/ci.yml:25-33`). CI has no app jobs; app builds
  go to TestFlight and Play by hand.
- **The iOS app and the share extension bundle a copy.** `ios/project.yml:37-41`
  (app) and `:161-165` (extension) copy `../server/public` in as a folder named
  `public`. `FaxRenderer.publicFolder` is `Bundle.main`'s `public`
  (`ios/ShareUI/FaxRenderer.swift:48-55`) and the page is loaded with
  `loadFileURL(page, allowingReadAccessTo: folder)` (`:186-192`). The same
  folder supplies the fonts the compose sheet's native fields register
  (`ios/ShareUI/SheetPage.swift:19`).
- **The Android app bundles a copy.** Gradle's `bundleRenderer` copies
  `server/public` into generated assets (`android/app/build.gradle.kts:78-83`).
  `FaxRenderer.kt` serves them through `WebViewAssetLoader` on
  `https://appassets.androidplatform.net` (`FaxRenderer.kt:48-49`, `:133-134`)
  with file access off and `blockNetworkLoads = true` (`:138-145`).
- **The list of forms is compiled into both apps.** `enum FaxForm` in
  `ios/Shared/Models.swift:157-214` and `enum class FaxForm` in
  `android/.../Models.kt:244-286` hold each form's id, picker label, check box
  names and `printsRE`. Everything that offers or composes a form walks the
  enum: the payload writer (`ios/Shared/Payload.swift:24-31`), the compose
  pager and its neighbour previews (`ios/ShareUI/CoverPreview.swift:166-176`,
  `:287`, `:349-358`; `android/.../CoverPager.kt:271-308`,
  `ComposeSheet.kt:486-491`), the sender (`Sender.swift:42`, `Sender.kt:30`)
  and the debug hooks (`FACSIMILE_FORM`, `ComposeView.swift:111`;
  `DebugHooks.kt:178`). Tests pin the order and labels
  (`ios/FacsimileTests/FacsimileTests.swift:45-55`,
  `android/.../FacsimileTest.kt:48-58`) and check the enum's checks and
  `printsRE` against the bundled templates
  (`ios/FacsimileTests/SheetFieldsTests.swift:14-21`).
- **Check box labels already come from the drawn sheet.** The fields script
  reads each `[data-check]` element's text (`ios/ShareUI/SheetFields.swift:201-203`,
  `android/.../SheetFields.kt:236`), so the native side shows what the
  template prints, not a label of its own.
- **Every receiver draws with its own copy.** iOS draws a received fax with
  the bundled page (`ios/Facsimile/Machine.swift:356`), again for a wider
  printer (`PrintWidth.swift:23`) and for the reader page (`Machine.swift:1019`).
  Android does the same (`Machine.kt:495`, `:589`).
- **The Pi and the Epson path draw with the server's live page.** The Pi
  loads `<server>/render/` (`pi/facsimile_pi.py:403`) and navigates to it
  again for every render (`:488`). The Worker's Epson path opens
  `https://facsimile.fyi/render/` in Browser Rendering for each fax
  (`server/src/epson-render.ts:14`, `:60`). Both pick up a deploy at once.
- **An unknown form draws the plain sheet.** The server's sanitizer keeps any
  `data-form` that matches `namePattern` (`server/src/sanitize.ts:74`,
  `allow.json` `^[a-z0-9][a-z0-9-]{0,31}$`); it does not check the name
  against a list. The renderer draws `_plain` when `BUNDLE.forms` has no such
  form (`render.js:824-833`): the TTI line and the payload, with the `h1`
  left in the message, and no check boxes. So an app at build 93 or earlier
  receiving a gift tag prints a plain sheet with the message and RE intact.
  Not verified on a device; read from the code.
- **What the native side calls.** `render(transmission, { dots, photos })`,
  `window.facsimile.last`, `pixelSize`, the fields script's DOM reads, and the
  `facsimile` message handler or `FacsimileAndroid` bridge. The page reports
  `version: 1` (`render.js:934`); no client reads it today.

## The plan

1. **One package, one manifest.** `build-forms.mjs` also writes
   `server/public/render/manifest.json`:

   ```json
   {
     "version": "<first 12 hex of the sha256 of the rest of the manifest>",
     "api": 1,
     "root": "/",
     "forms": [
       { "id": "standard", "label": "STANDARD", "re": true,
         "checks": [{ "name": "urgent", "label": "URGENT" }, ...] },
       ...
       { "id": "gift", "label": "GIFT TAG", "re": true, "checks": [...] }
     ],
     "templates": ["addressed", "attention", ..., "urgent"],
     "files": { "render/index.html": "sha256-...", "forms/gift.css": "sha256-...",
                "render/render.js": "sha256-...", ... }
   }
   ```

   `checks` (names and printed text) and `re` (`data-slot="re"` present) are
   read from each template, so they cannot disagree with it. Order, label and
   whether a form is offered come from a new hand-edited
   `server/public/forms/forms.json`, the one place a form is listed. A
   template not in `forms.json` fails the check; so does a listed form with no
   template. `none` is not in the manifest: it is the payload with no
   `data-form`, drawn by `_plain`, and the apps keep it first. `files` covers
   everything the page loads; demo and sample files are left out if the page
   does not load them. The manifest is served at `/render/manifest.json` as a
   static file with `Cache-Control: no-cache` (`site/_headers`) so a client
   revalidates with its ETag.

   Found in code (phase 0): the version hashes `api`, `root`, `forms`,
   `templates` and `files`, not the files list alone, so a deploy that only
   changes what `forms.json` offers still makes a new version. `templates`
   lists every form the package draws, offered or not: `forms` leaves out a
   form with `"offered": false`, and plan 5 needs to tell a withdrawn form
   (drawn) from an unknown one (checked for). `root` is where `files` paths
   start, resolved against the manifest's URL: `/` for the current package,
   `/render/api/<n>/` for a kept older one. The same manifest is written to
   `/render/api/1/manifest.json`, the path the apps ask for.
2. **The pickers read the manifest.** `FaxForm` becomes a struct (`id`,
   `label`, `checks`, `printsRE`) with `none` as a constant, built from the
   active package's manifest. Order is the manifest's. The compose pager,
   neighbour previews, payload writer and debug hooks take the list instead
   of `allCases`/`entries`. The first launch after install reads the bundled
   manifest, so the picker works offline from the start.
3. **The apps download and keep packages.** At launch, on foreground and in
   background refresh, the app fetches `/render/manifest.json`. If its
   `version` differs from the active one and its `api` is one the app
   supports, it builds `renderer/<version>/` in the app group container
   (Android: the app's files dir): a file whose hash matches a file in the
   bundle or the active package is copied from there, the rest are
   downloaded. Fonts are not in the package: activation copies the bundle's
   font library into the folder, so the page's relative font URLs and
   iOS's single read-access folder work as today, and fonts are never
   downloaded. Each file is checked against its hash; one
   mismatch discards the folder (a deploy between the manifest and the file
   fetch looks like this, and the next check tries again). A complete folder
   is made active by writing its version to the app group's defaults (Android:
   `SharedPreferences`). The previous package is kept until the next one is
   active; older ones are deleted. The share extension never downloads: it
   reads the active version at start, and the bundled one if none.
4. **The renderer draws from the active package.** iOS:
   `FaxRenderer.publicFolder` returns the active folder, or the bundle's;
   `loadFileURL(page, allowingReadAccessTo:)` takes that folder, so the page's
   relative URLs and its CSP (`'self'`) work as today. Android: a second path
   handler, `/pkg/` to `InternalStoragePathHandler(context, activeDir)` on the
   same origin, and `PAGE` points there when a package is active;
   `blockNetworkLoads` stays on. A web view that loaded one version reloads
   the page before its next render when the active version changed. The
   native fonts (`SheetFont`) keep registering from the bundle: fonts change
   with an app build only (see "Decided").
5. **Never block a print on the network.** A received fax draws with what is
   on disk. One exception: a transmission whose `data-form` is not in the
   active manifest triggers one manifest check; if a newer compatible package
   is complete within the render's existing timeout, it draws with it,
   otherwise it draws as today (plain). Either way the result is logged with
   the form id and both versions.
6. **Forms are never removed from the package.** A form taken out of the
   pickers gets `"offered": false` in `forms.json`: it leaves the manifest's
   `forms` but its template and stylesheet stay, so faxes already sent, kept
   sources drawn again for a wider printer, and sent faxes printed later all
   still draw it. Ids are never renamed; a label can change freely, since the
   payload carries only the id.
7. **`api` guards the native contract.** `api` is `window.facsimile.version`.
   It goes up only when a package would break what the native side calls
   (point "What the native side calls" above) or needs native support a form
   cannot carry by itself, such as a new editable slot. An app ignores a
   manifest whose `api` it does not support and keeps its last package. A
   form or renderer change that keeps the contract ships with a deploy.

### Chosen and the alternatives

Chosen: download a verified package to disk and load it as a local folder.
The page loads the same way it does now (file:// on iOS, the asset loader
origin on Android), so the CSP, `blockNetworkLoads`, photo data URLs and the
share extension's offline drawing stay as they are, and printing in the
background never waits on facsimile.fyi.

- **Load `https://facsimile.fyi/render/` in the web view**, as the Pi and the
  Epson path do. Less app code, and every client is current at once. But
  every preview and every received fax needs the network, or relies on
  WKWebView's and Android WebView's HTTP caches, which the apps cannot pin or
  inspect and which may be evicted; Android would have to lift
  `blockNetworkLoads`; a page with access to the native bridge would change
  with each deploy with no integrity check; the share extension would draw
  nothing offline. Rejected.
- **Download only form templates and stylesheets** and inject them into the
  bundled renderer. Smaller downloads, but a form that needs renderer code
  (the gift tag needed 197 lines of `render.js`) would still need a build,
  and `bundle.js` and the stylesheet links would have to become dynamic.
  Rejected.

### Decided

All by Nicholas in #a-facsimile on 2026-12-21.

- **No signing.** HTTPS to facsimile.fyi and the sha256 of every file in the
  manifest are enough; the manifest is not signed.
- **Fonts live in the build.** The apps ship a library of fonts, and the
  package does not carry font files. A form may use any font in the library;
  `build-forms.mjs --check` fails when a stylesheet names a font the library
  lacks. A form that needs a new font needs an app build that adds it to the
  library first. The native fields keep registering fonts from the bundle.
- **Older apps keep a package.** When `api` goes up, the server keeps
  serving the last package built for each older `api`, at
  `/render/api/<n>/manifest.json` with its files beside it. An app asks for
  the manifest of the highest `api` it supports.
- **Seasonal forms by deploy.** A seasonal form is offered or withdrawn by a
  deploy that edits `forms.json`. Its template may stay in the package while
  `forms.json` does not list it as offered; the manifest carries no dates.
- **No staged rollout.** A deploy's package goes to every app on its next
  check.
- **Forms are named by id, not by number.** Each layout has a standard
  string id (`standard`, `banner`, `gift`), already what the payload's
  `data-form` carries. The board's numbers (`01` to `13`) are not ids and do
  not set the order: `forms.json` lists ids in picker order. Code and tests
  refer to forms by id, never by position or `ordinal`.

## Version skew

- **Sender newer than receiver (form unknown to the receiver).** A receiver
  with this plan fetches the package once (plan 5); one without it (builds up
  to the last one before phase 3) prints the plain sheet: TTI line, RE and
  message, no check boxes, no form artwork (`render.js:826`). That is the case
  today for the gift tag on build 93 and older.
- **Same form, different versions.** Sender and receiver each draw the
  template they hold. The payload names the form, not its version, so a
  receiver one deploy behind draws the earlier layout of the same form. The
  sender's preview can differ from the receiver's paper until the receiver
  updates. Not treated as an error.
- **Receiver newer than sender.** The receiver draws the form as it now is.
  A form no longer offered still draws (plan 6).
- **Pi and Epson.** Both load the live page per render, so they are always
  on the newest package and need no change. A Pi pointed at another server
  draws that server's forms.
- **Sender-drawn rows** (`2026-12-20-sender-drawn-sheets.md`). Once senders
  upload rows at 384 and 576, a receiver at those widths prints the sender's
  pixels, so for those widths skew stops mattering: the sheet is what the
  sender's package drew. Other widths (the reader's 480, a widget) and old
  senders still draw from HTML with the receiver's package. That plan's
  "one render path" holds: the sender draws its rows with the active
  package. The TTI atlas it adds goes in the package and the manifest's
  `files` like any other file; since the TTI writers are native, a change to
  the atlas format is an `api` change.
- **Old app builds.** Builds without phase 2 never download and keep drawing
  from their bundle, as now. Their pickers stay as built. Nothing on the
  server changes for them: the manifest is a new file and the renderer's
  paths are unchanged.

## Phases

One PR each. iOS and Android change in the same PR from phase 1 on, as
PR #150 did.

0. **Manifest.** `forms.json`; `build-forms.mjs` writes `manifest.json` and
   its `--check` fails on a stale manifest, a template missing from
   `forms.json`, or a listed form with no template; `Cache-Control` for
   `/render/manifest.json` in `site/_headers`; README "Templates" and
   cover-sheets.md "Adding a form" gain the `forms.json` step.
   Exit: `npm run check` passes; a vitest test reads the manifest and checks
   every form's `checks` and `re` against its template and that `files`
   hashes match the files; `wrangler dev` serves `/render/manifest.json`
   with the header.
1. **Pickers from the bundled manifest.** `FaxForm` becomes a struct read
   from the bundled `public/render/manifest.json` on both platforms; every
   use of `allCases`/`entries` and `ordinal` moves to the list. The order
   tests compare the list with the manifest instead of a literal, and
   `SheetFieldsTests` checks the manifest against the templates.
   Exit: iOS and Android unit tests; on the simulator and emulator the
   compose pager shows the same 14 pages in the same order as build 94
   (screenshots of `FACSIMILE_FORM=gift` and `form=gift`).
2. **Package store and loading.** Download, hash check, staging, activation
   and pruning; `FaxRenderer` loads from the active folder; the share
   extension reads the active version; a debug override for the manifest URL.
   Exit: unit tests against a local stub serving a package with one extra
   test form: it becomes active and its form is in the list; a file with a
   wrong hash leaves the previous package active; a manifest with an
   unsupported `api` is ignored; offline launch uses the bundle. On the
   simulator and emulator, pointed at `wrangler dev` with a test form added
   to `forms.json`, the form appears in the pager without a rebuild and a
   render capture at 384 and 576 matches `scripts/check-render.mjs`'s output
   for the same sample. On one iPhone: a draw from the app group folder in
   the share extension (not verified that WKWebView may read the group
   container this way; this exit test is where it is found out).
3. **Unknown forms on receipt.** Plan 5 on both platforms, with the log line.
   Exit: a test with a renderer stand-in: a transmission naming a form the
   active manifest lacks makes one manifest check, draws with the new package
   when it arrives in time, and draws once without it when it does not. On
   hardware: a form added on `wrangler dev` sent from one phone prints its
   artwork on the other phone in the background with no app build.
4. **First form without a build.** The next new form ships through
   `forms.json` and `render.js` only. Exit: the PR touches no file under
   `ios/` or `android/`, and after deploy it appears in the pickers of the
   phase 3 builds on Nicholas's iPhone and Android phone.

## Not decided here

- **Background refresh budget.** How often iOS background refresh actually
  runs for this app is not measured; a package may reach a phone only when
  the app is next opened or a fax names a form it lacks.
- **Web sender.** If Facsimile gets a web sender, it would load
  `/render/` live, as the Pi does, and read the same manifest.
