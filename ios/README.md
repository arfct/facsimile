# Facsimile for iOS

The app, a widget extension and a share extension, as described in
`docs/plans/2026-12-12-first-build.md` ("The iOS app"), and a prototype
Messages extension. iOS 26 or later,
Swift 6, SwiftUI. The Xcode project is generated from `project.yml` and is not
committed.

| Target | Bundle ID | Sources |
|---|---|---|
| Facsimile (app) | `com.artifact.facsimile` | `Facsimile/`, `Shared/`, `ShareUI/`, `../server/public` |
| FacsimileWidget | `com.artifact.facsimile.widget` | `FacsimileWidget/`, `Shared/` |
| FacsimileShare | `com.artifact.facsimile.share` | `FacsimileShare/`, `Shared/`, `ShareUI/` |
| FacsimileMessages | `com.artifact.facsimile.imessage` | `FacsimileMessages/`, `Shared/`, `ShareUI/`, `../server/public` |
| FacsimileTests | | `FacsimileTests/` |

- `Shared/`: models, the API client, the app group store, the HTML payload
  builder, phone number conversion, the sheet view the widget draws.
- `ShareUI/`: the compose sheet and the contact picker, used by the share
  extension and by the app's own FAX sheet (see "The FAX sheet").
- `../server/public` is copied into the app as a folder named `public`. The
  app loads `public/render/index.html` in an off-screen `WKWebView`.

## The FAX sheet

The sheet being sent is the compose surface (`ShareUI/ComposeView.swift`,
`ShareUI/CoverPreview.swift`, `ShareUI/SheetPage.swift`,
`ShareUI/SheetFields.swift`). It is the same in the app and in the share
extension.

- **Pages.** One page per form (`FaxForm`, NONE first), swiped sideways. The
  page shown is the form sent; the dots under the sheet name it and jump to a
  page. Each page scrolls on its own. What is typed, ticked and attached is the
  same on every page.
- **Drawing.** `CoverPreviews` draws the page shown and one either side with
  `FaxRenderer` and the bundled renderer page, with a blank RE line and no
  message, in SD (384 dots), or in HD (576) with HD PREVIEWS on
  (`Shared/PreviewDots.swift`). The setting is on FAX NUMBER and is kept in the
  app group, since the share extension cannot read the app's settings; the
  sheet takes the width when it opens. The default printer does not change it,
  and what is sent and printed does not follow it. The page then reports where its slots are
  (`SheetFields.script`): the message, the RE line, each check box, each place
  the recipient prints. The bitmap is cut at the message into what prints
  above it and what prints under it.
- **Scale.** Every dot bitmap in the app (the sheet's pages and photos, the
  photo preview, the roll, the widget) fills the width it has and is smoothed
  (`Shared/DotScale.swift`), so the paper is the same width in SD and HD. The
  sheet's paper is the page less an 8-point margin either side, 768 points at
  most: 386 points on a 402-point iPhone.
- **HD on the roll.** With HD PREVIEWS on, a fax scrolled on screen is drawn
  again at 576 dots by `PrintWidth`, as for a 576-dot printer, and replaces its
  SD picture. A fax whose source was not kept stays in SD, and so does one
  while it prints.
- **Fields.** RE and the message are text fields set over the drawn form in
  the slot's own face, size and line height (the bundled Roboto Mono and
  Roboto Flex, registered by `SheetFont`). A tap on a check box ticks it and
  the page is drawn again; the boxes go in the payload's `data-checks`. A tap
  where the recipient prints opens TO, as the TO row above the pages does. A
  sheet with no form has its RE line as the message's heading. A form with no
  RE line (ROUTING SLIP, WHILE YOU WERE OUT) has no RE field and prints no RE.
- **Appending.** The message grows downwards and pushes the rest of the form
  down. Each photo follows the message in print order, 20 dots apart, in the
  dots it prints in (`Dither`, the previews' width, the whole sheet). A box with a minimum height (BANNER's
  COMMENTS) fills before the sheet grows. A tap on a photo opens its preview;
  a long press offers EDIT, CROP and REMOVE.
- **Crop.** `docs/plans/2026-12-19-photo-crop.md`. A photo is decoded at up to
  1728 pixels wide (`ImageScaler.source`; fewer for a photo taller than 3:4,
  never under 576) and keeps that source, its crop (`Shared/PhotoCrop.swift`:
  a ratio and a rectangle in fractions of the source) and the cropped image,
  576 wide at most, which is what is dithered, previewed, sent and printed.
  CROP (`ShareUI/PhotoCropView.swift`) is pushed from the preview's toolbar,
  or opens in a sheet of its own with CANCEL from the photo's menu: pinch to
  zoom (1 to 3), drag to move, the ratios in a row, RESET and DONE.
  `FacsimileUITests/PhotoCropUITests` drives it
  (`TEST_RUNNER_FACSIMILE_CROP_SHOTS=/dir` keeps its screenshots).
- **Drawing and stickers.** `docs/plans/2026-12-30-draw-and-stickers.md`. A
  stylus draws on the sheet at once; DRAW lets a finger draw, and two scroll.
  STICKERS puts on one of `../stickers/`, or of the private Magic Cap ones once
  `../scripts/fetch-stickers.sh` has run (bundled as a folder; hidden when
  `stickers.json` lists none). `Marks` holds the strokes and stickers in sheet
  widths, `MarksSurfaceView` (`ShareUI/MarksView.swift`) reads the touches from
  the page's scroll view, and `MarksLayer` draws them as the 1152-pixel PNG
  that goes last in the article. `FacsimileUITests/DrawUITests` drives it with a
  finger (`TEST_RUNNER_FACSIMILE_DRAW_SHOTS=/dir` keeps its screenshots;
  `TEST_RUNNER_FACSIMILE_SEND_SERVER=http://localhost:8791` also sends one
  through a local server). The Simulator has no Apple Pencil.
- **Sending.** In the app the sheet is full screen. SEND closes it, the number
  is heard dialling, and the fax comes out of the slot in SENT once it is
  drawn. One that is not sent opens again as it was. MYSELF on this phone and
  the share extension stay open and show their own result.
- **Keyboard.** The bar under the pages (ADD PHOTOS, DRAW, STICKERS, the form's
  name and dots, HIDE KEYBOARD) rides above the keyboard, and the page scrolls the
  field being typed in above it. SEND is in the navigation bar, which the
  keyboard does not cover.
- **MYSELF.** A self send prints the content alone: one bare sheet, no pages,
  typed on in the same way.
- **An attached fax** (FORWARD and SEND AGAIN; `ShareUI/AttachedFax.swift`).
  The sheet shows it as it prints if sent now, with today's date, the TO picked
  and this machine as the sender, and nothing on it can be changed. ADD COVER,
  under TO, brings the form pages, fields and photos, and the attached fax
  prints on under each page's form, scrolled with it. See "FORWARD" and
  "SEND AGAIN".
- Text or a link shared from another app starts the message and can be typed
  over.

What the sheet shows is the phone's own drawing. The receiving machine draws
the fax again from the payload, so line breaks can differ on a machine of
another width. A form's RE row shows while RE is empty, and is left out of the
print unless the fax has marks, which are placed from the sheet's top.

## Build

```sh
cd ios
xcodegen generate
xcodebuild -project Facsimile.xcodeproj -scheme Facsimile \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -derivedDataPath /tmp/facsimile-dd \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build
```

Sign ad hoc (`CODE_SIGN_IDENTITY=-`) for the Simulator. Xcode then writes the
app group entitlement into each binary's `__TEXT,__entitlements` section and
`xcrun simctl get_app_container <udid> com.artifact.facsimile groups` finds the
shared container. With `CODE_SIGNING_ALLOWED=NO` the build succeeds but the
binaries carry no entitlements, so the app group is not guaranteed; the store
then falls back to the app's own Application Support and logs it.

A device build needs the App ID, the app group and profiles registered for team
`TVA9Z8LD95`. None of that exists yet.

Tests: replace `build` with `test` and use `-destination 'platform=iOS Simulator,id=<udid>'`.

## The Messages extension

A fax written and sent in iMessage
([plan](../docs/plans/2027-01-01-messages-faxes.md)). SEND A FAX opens the FAX
sheet with no TO. ADD posts the fax and puts its bubble in the message field;
the person sends it with Messages' own button. Removing it from the field
deletes it from the server.

The message's URL carries the fax's ID and a secret (`Shared/FaxMessage.swift`).
Each bubble fetches the fax with them, draws it once, and asks every 10 seconds
while it is on screen how far it got. The whole fax is in the thread: Messages
gave a bubble 1,720 points when asked, in the iOS 27.2 simulator. PRINT on a received bubble sends the fax
to the machines of whoever pressed it.

The iOS 27.2 simulator never gives a live bubble its message, so there a bubble
draws the last fax added; phone builds leave that code out. To see it as the
receiver does, set `messages.simulator.received` in the app group's defaults.
Live bubbles between two phones are not verified (#198).

`FacsimileUITests/MessagesUITests` drives it in the simulator's Messages and
saves screenshots. It is skipped unless `TEST_RUNNER_FACSIMILE_MESSAGES_SHOTS`
names a folder. It needs the app set up first, and does not install it:
`xcrun simctl install` the build each time.

## Version and build numbers

`MARKETING_VERSION` in `project.yml` is the version, for both apps (Android
reads it too). The build number is not in the project: each build gets it from
git (`../scripts/build-number.sh`; Primer, "Version and build numbers"). A
commit on `main` is `main`'s commit count, with no offset; any other commit is
the count where it left `main`, a period and its own commits since (`22.3`).
`scripts/stamp-build.sh`, a build phase of the app and each extension, writes
that number into each built `Info.plist` as `CFBundleVersion`, and the commit as `FacsimileCommit`, so every target
carries the same number (App Store Connect refuses an extension whose number
differs) and Debug and Xcode builds are numbered too. `CURRENT_PROJECT_VERSION`
is `0`, seen only where git can't be read, and a Release build without git
fails. Setup shows VERSION, e.g. `0.1 (23) · 0AEFDFC`.

To upload to TestFlight, from a clean checkout:

```sh
scripts/release.sh ios            # from the repository's root
scripts/release.sh ios --dry-run  # everything but the upload
```

It refuses uncommitted changes, stops unless the number is above App Store
Connect's highest build of any version (`scripts/asc-latest-build.py`, with
the API key in `~/.appstoreconnect`), archives Release with
`CURRENT_PROJECT_VERSION` and `FACSIMILE_COMMIT` on the command line, checks
that the app and each extension carry that number and commit, then exports
and uploads. A branch build (`22.3`) goes to testers only. `--build N`
overrides the number. The first three TestFlight builds (1 to 3) went out as
version 1.0, because XcodeGen writes 1.0 into `CFBundleShortVersionString`
unless told. It is now `$(MARKETING_VERSION)`, set to 1.0 to stay on the
version that passed Beta App Review. Builds since are numbered by the commit
count, above them.

## Generated files

- `Facsimile/AppIcon.icon` is the Icon Composer bundle for the FAX mark,
  `../docs/design/logo/fax.svg`. Edit it in Icon Composer.
- `scripts/make-fixtures.py` cuts four fixture sheets out of
  `docs/design/cover-sheets-board-1bit.png` into `Facsimile/Fixtures/` (needs Pillow).
- `../tools/sounds.py` writes `Facsimile/Sounds/*.wav`.

## Debug hooks

Debug builds read these from the environment. Pass them through `simctl` with
the `SIMCTL_CHILD_` prefix:

```sh
SIMCTL_CHILD_FACSIMILE_MACHINE_NAME=NICHOLAS \
SIMCTL_CHILD_FACSIMILE_MACHINE_NUMBER=+15105550142 \
xcrun simctl launch --terminate-running-process <udid> com.artifact.facsimile
```

| Variable | Effect |
|---|---|
| `FACSIMILE_RESET=1` | Forget the machine, the saved faxes, the recent recipients and the saved people |
| `FACSIMILE_SERVER=url` | Server to register with (default `http://localhost:8791` on the simulator, `https://facsimile.fyi` on a phone) |
| `FACSIMILE_MACHINE_NAME`, `FACSIMILE_MACHINE_NUMBER` | Ask for a code, claim this number with `FACSIMILE_CODE` and skip setup |
| `FACSIMILE_CODE=digits` | The code to claim with. Unset, it is `000000` on the simulator (the `VERIFY_DEV_CODE` of `server/.dev.vars.example`) and nothing on a phone, where the hooks cannot claim |
| `FACSIMILE_SETUP_NAME`, `FACSIMILE_SETUP_NUMBER` | Fill in the setup sheet, press VERIFY, type `FACSIMILE_CODE` into step 2 and press CLAIM, through the sheet itself. With a wrong code the sheet stays on step 2 showing the rejection |
| `FACSIMILE_SETUP_PAUSE=s` | Seconds between those steps, for screenshots (default 3) |
| `FACSIMILE_SKIP_SETUP=1` | Do not open setup when there is no machine |
| `FACSIMILE_FAKE_MACHINE=NAME` | Save a made-up claimed machine (`+1 510 555 0142`, handle `4M8RZT2KQB`) with no server. Polls fail; the sheets work. For screenshots |
| `FACSIMILE_FAKE_NUMBERS=1` | Give the machine an account of three made-up addresses (`margot@example.com` the default, two phone numbers) with no server, for screenshots of FAX NUMBERS. Needs a machine: with `FACSIMILE_FAKE_MACHINE` |
| `FACSIMILE_LINK=url` | Open this link from inside the app after launch, through the same handler as `onOpenURL` (a person's `/to/` link, or a reader's `https://facsimile.fyi/r/ABCD-EFGH`, which opens PAIR THIS E-READER?) |
| `FACSIMILE_NET_PRINTER=host:port` | Add a network NT-861 at that address, first and the default (`127.0.0.1:<port>` is the Mac, for a stand-in printer) |
| `FACSIMILE_NET_ADD=host:port` | Add what answers there, as ADD MACHINE's ADD does |
| `FACSIMILE_NET_TEST=1` | With either of those, print a test sheet on it |
| `FACSIMILE_NET_FOUND=host:port` | Run ADD MACHINE's network search on that host only |
| `FACSIMILE_FOUND=P1-85F9,+GB03,AirPods` | Fill ADD MACHINE's NEARBY list with made-up devices; `+` marks one that advertises a printer service |
| `FACSIMILE_DEFAULT=screen\|name` | Make ON SCREEN or the saved printer of that name the default machine, which sets the FAX sheet's preview width (with `FACSIMILE_FAKE_PRINTERS=1`, `M02 Pro` is 576 dots) |
| `FACSIMILE_RENDER_MANIFEST=url` | Check this renderer manifest instead of the server's `/render/api/<n>/manifest.json`, for a `wrangler dev` with a test form in `forms.json`. The app downloads and activates its package at launch and on each return |
| `FACSIMILE_FORM=id` | Open the FAX sheet on that cover sheet, by its id in the renderer manifest (`standard`, `stamp`, `gift`) |
| `FACSIMILE_RE=text`, `FACSIMILE_MESSAGE=text` | Fill the FAX sheet's RE and MESSAGE |
| `FACSIMILE_TO=number`, `FACSIMILE_TO_NAME=name` | Open the FAX sheet to that recipient |
| `FACSIMILE_SEND_AGAIN=id` | Open the FAX sheet on that sent fax, as SEND AGAIN does (with `FACSIMILE_SENT_FIXTURES=1`: `sent-fixture-1` to `-3`). `FACSIMILE_TO` and `FACSIMILE_MYSELF` change its TO |
| `FACSIMILE_FORWARD=id` | Open the FAX sheet on that received fax, as FORWARD does; `last` is the newest. Its source must be kept, which the fixtures' is not |
| `FACSIMILE_COVER=1` | Press ADD COVER on that sheet, or on SEND AGAIN's |
| `FACSIMILE_FORM_SWIPE=0.5` | Leave the FAX sheet's form pages that far towards the next page, as if held mid-swipe |
| `FACSIMILE_FIXTURES=1` | Put the fixture sheets on the roll, from MARGOT with handle `7K3M9QXA2F` |
| `FACSIMILE_PRINT_FIXTURE=1` | Print a fixture 2.5 s after launch, with sounds |
| `FACSIMILE_SEND_TEST=number` | Send a test fax (text, RE line, one photo) through the share extension's code |
| `FACSIMILE_SHOW=setup\|machine\|add-machine\|reader\|number\|add-number\|compose\|picker\|myself\|widgets\|widgets-short` | Open FAX NUMBER (`machine` or `printer`: on the first printer's page; `add-machine`: on ADD MACHINE; `reader`: on the e-reader's page; `number`: on the account's second address's page; `add-number`: on ADD FAX NUMBER), the FAX sheet, the FAX sheet's TO picker (`myself`: on MYSELF's devices), or an in-app drawing of the widget at three sizes (`widgets-short`: with the top 160 rows of the latest fax, a sheet that fits) |
| `FACSIMILE_MYSELF=screen\|name` | Open the FAX sheet on that MYSELF device (`screen`: ON SCREEN; else a saved printer's or a made-up machine's name) |
| `FACSIMILE_MYSELF_MACHINES=1` | OTHER MACHINES lists made-up machines (KITCHEN, STUDIO IPAD) instead of asking the server |
| `FACSIMILE_MYSELF_NEARBY=name,…;address,…` | NEARBY's Bluetooth and network results without searching: each name as a found device (only clear printers show), each address as an ESC/POS host |
| `FACSIMILE_SETUP_SCROLL=end` | With `FACSIMILE_SHOW=setup`, open the sheet scrolled to its end (READ RECEIPTS, VERSION) |
| `FACSIMILE_COMPOSE_PHOTOS=n` | Open the FAX sheet with n sample photos attached (at most 4) |
| `FACSIMILE_COMPOSE_PHOTO_FILE=path` | And attach this image file first (a path on the Mac works in the Simulator) |
| `FACSIMILE_COMPOSE_DITHER=method` | Each attached photo's dithering method (`atkinson`, `dbs`, `floyd-steinberg`, `bayer`, `halftone`, `threshold`, `von-b`) |
| `FACSIMILE_COMPOSE_LEVELS=1` | And AUTO LEVELS on |
| `FACSIMILE_COMPOSE_CONTRAST=1` | And HIGH CONTRAST on |
| `FACSIMILE_CHECKS=urgent,reply` | Tick those check boxes on the FAX sheet |
| `FACSIMILE_COMPOSE_FOCUS=message\|re` | Start typing in that field of the page shown, so the keyboard is up |
| `FACSIMILE_COMPOSE_SCROLL=bottom` | Scroll the page shown to its end |
| `FACSIMILE_COMPOSE_PREVIEW=1` | Open the first photo's black and white preview, where the methods swipe |
| `FACSIMILE_COMPOSE_CROP=1` | Open the first photo's CROP screen, as the sheet photo's menu does |
| `FACSIMILE_CROP_RATIO=1:1` | Crop each attached photo to that ratio (`original`, `1:1`, `4:3`, `3:4`, `16:9`, `9:16`) |
| `FACSIMILE_CROP_ZOOM=2` | And zoom it in that far (1 to 3) |
| `FACSIMILE_CROP_CENTER=0.4,0.5` | And centre it there, in fractions of the photo's width and height |

Against a local server, `server/.dev.vars` needs `VERIFY_DEV_CODE=000000`
(copy `server/.dev.vars.example`); with it no text is sent and that code
claims any number.

## Links to a person

`docs/plans/2026-12-12-deep-links.md`. The app opens
`https://facsimile.fyi/to/<HANDLE>/<NAME>` (Universal Links:
`applinks:facsimile.fyi` in `Facsimile.entitlements`) and
`facsimile://to/<HANDLE>/<NAME>` (`CFBundleURLTypes`), both through
`onOpenURL` in `FacsimileApp.swift`.

- **Parser:** `Shared/DeepLink.swift`. Scheme, host and kind are read in any
  case. The handle is 10 Crockford base32 characters, read with `I` and `L`
  as `1` and `O` as `0`, kept in upper case. The name is percent-decoded,
  trimmed and otherwise kept as written; **a name over 32 characters is cut to
  its first 32**, not refused (Android does the same). No name, or an empty
  one, is nil. Another host, another kind or a bad handle is not a link: the
  app opens and does nothing. The fixtures are
  `docs/fixtures/deep-links.json`, an array of `{url, handle, name}` with
  `handle` and `name` null for a URL that is not a link; `DeepLinkTests`
  reads that file and Android's tests read the same one. Keep the 33-character
  fixture in ASCII: Swift counts characters, Kotlin UTF-16 units.
- **The add sheet** (`Facsimile/AddPersonView.swift`, title PERSON): NAME,
  `~HANDLE` under it, ADD and FAX. FAX saves and opens the FAX sheet on the
  person. A link opened before setup is kept and the sheet opens once the
  machine is claimed.
- **People** are in `people.json` in the app group, beside `recents.json`: a
  handle and a name each, sorted by name. The picker lists them as PEOPLE after
  MYSELF. A recipient with a handle is sent as `~HANDLE` in `to`
  (`Recipient.address`) and shown as `~HANDLE`.
- **Long press on a fax** whose `from.handle` is set offers REPLY (the FAX
  sheet on `~HANDLE` with the sender's name) and ADD SENDER (the add sheet),
  in the same menu as PRINT when a printer is chosen, and DELETE last, in red
  (docs/plans/2026-12-21-print-and-delete.md). A fax without a handle offers
  PRINT and DELETE, or DELETE alone without a printer. Either has FORWARD too,
  above PRINT, when its source is kept and it is not printing. On SENT a long press
  offers SEND AGAIN (its HTML and photos still kept), PRINT (a printer chosen
  and the sheet drawn) and DELETE. PRINT shows
  the printer it would go to under it, and PRINT TO…, with more than one
  printer or the only one off, lists each to print on that one alone
  (docs/plans/2026-12-29-print-to-menu.md). PRINT on a
  sent fax is one print job in the same queue as received faxes, keyed by its
  id; its status line sits under the paper above the TO lines. DELETE acts at
  once: it removes the fax and its files, drops a print job waiting for it and
  a receipt not yet sent, and is not offered while the fax is printing. A sent
  fax with a recipient not final, or within the 99-hour hold, is deleted on
  the server too with `DELETE /api/v1/faxes/{id}`; one that fails is kept in
  `sent-deletes.json` and tried again on each poll and when the app becomes
  active, until the server
  answers `200` or `404` or the hold is over.
- **The machine's handle** from the claim is kept in `machine.json`.

`xcrun simctl openurl <udid> 'facsimile://to/7K3M9QXA2F/MARGOT'` raises
SpringBoard's "Open in Facsimile?" prompt, which a headless simulator cannot
tap. `FacsimileUITests/DeepLinkUITests` answers it:

```sh
TEST_RUNNER_FACSIMILE_OPEN_LINK='facsimile://to/7K3M9QXA2F/MARGOT' \
TEST_RUNNER_FACSIMILE_LINK_TAP=ADD \
xcodebuild … test-without-building -only-testing:FacsimileUITests/DeepLinkUITests/testOpenLink
```

`TEST_RUNNER_FACSIMILE_LINK_TAP` is ADD or FAX, or unset to leave the sheet up;
`TEST_RUNNER_FACSIMILE_LINK_HOLD` is the seconds to stay for a screenshot.
`testLongPressFax` with `TEST_RUNNER_FACSIMILE_LONG_PRESS=REPLY` (or
`ADD SENDER`, `FORWARD`, `SEND AGAIN`, `PRINT`, `PRINT TO…`, `DELETE`) long-presses the roll; launch with
`FACSIMILE_FIXTURES=1` first (add `FACSIMILE_FAKE_PRINTERS=1` for PRINT). For
SENT, launch with `FACSIMILE_SENT_FIXTURES=1 FACSIMILE_ROLL=sent` and set
`TEST_RUNNER_FACSIMILE_ROLL=sent`. `TEST_RUNNER_FACSIMILE_MENU_HOLD=<seconds>`
holds the menu open first; `TEST_RUNNER_FACSIMILE_MENU_SHOT=<path.png>` saves
the open menu and `TEST_RUNNER_FACSIMILE_AFTER_SHOT=<path.png>` the screen two
seconds after the item is pressed. With `PRINT TO…`,
`TEST_RUNNER_FACSIMILE_PRINT_TO=<NAME>` then picks that printer, and
`TEST_RUNNER_FACSIMILE_PRINT_TO_SHOT=<path.png>` saves the screen after it.

## FORWARD

`docs/plans/2026-12-29-forward-and-resend.md`, step 3. A received fax's
long-press menu, and VoiceOver's actions, offer FORWARD while its source is
kept (`FaxStore.hasSource`) and it is not printing. It opens the FAX sheet with
the fax attached and TO empty: SEND waits for one to be picked.

- **The payload** is made by `Shared/AttachedPayload.swift` alone: the cover's
  `article`, or an empty one, then the fax with who sent it, to whom, when and
  its REF, from the kept transmission. Numbers go masked or not at all. The
  received HTML is read tag by tag and written again from the server's
  allowlist, so nothing in it leaves its own `article`. A fax that carries
  others is flattened, four `article`s at most. An `article` over 16,384 bytes
  is not sent: NOT SENT. ATTACHED FAX OVER 16 KB, or COVER OVER 16 KB.
- **The cover** starts on the first form after NONE. With NONE and nothing
  typed or attached there is no cover. REMOVE COVER keeps what was typed for
  ADD COVER again. It takes four photos, or what the attached fax leaves of the
  server's eight.
- **Photos** of the attached fax go up unchanged, each as its own type; the
  sent record keeps the types (`SentFax.photoTypes`).
- **MYSELF** prints it with no header of this machine and no FORWARDED BY. The
  original's own header stays.

`docs/fixtures/forward` holds the payload cases Android and the server test
too (`AttachedPayloadTests`, `server/test/forward-fixtures.test.ts`).
`FacsimileTests/ForwardTests` sends to a stand-in server on 127.0.0.1.
`FacsimileUITests/ComposeSheetUITests/testForwardWithCover` sends one from the
sheet, with the app claimed on a local `wrangler dev`.

## SEND AGAIN

`docs/plans/2026-12-29-forward-and-resend.md`, step 1. A sent fax's long-press
menu, and VoiceOver's actions, offer SEND AGAIN in every delivery state while
its HTML and every photo are still kept (`FaxStore.hasSentSource`). It opens
the FAX sheet with the fax attached (`FaxAttachment`) and TO set to its first
recipient, which can be changed. SEND posts the kept HTML and JPEGs as they
are, under a new fax ID and new photo IDs, through the same `Sender` code as
any fax, and keeps a new record in SENT. Nothing on the paper says it is a
repeat. To MYSELF it goes or prints as a typed fax does, the content alone. A
fax first sent to one machine under MYSELF opens on this machine's number, not
on that machine: the record does not say which it was. Sent so, it goes to
every machine of the account.

With a cover the fax goes attached under it, marked `again`, as FORWARD's does.
`FacsimileTests/SendAgainTests` sends to a stand-in server on 127.0.0.1.

## MYSELF

MYSELF in TO opens a list of devices (`ShareUI/MyselfList.swift`, the
grouping in `Shared/Myself.swift`), per
`docs/plans/2026-12-19-print-to-myself.md`:

- **THIS PHONE**: ON SCREEN, then each saved printer, on or off. The app
  copies its printer list to `local-printers.json` in the app group whenever
  it changes, so the share extension lists them too.
- **OTHER MACHINES**: `GET /api/v1/account/machines`, name and kind. On
  failure a quiet line takes their place.
- **NEARBY** (app only): ADD MACHINE's Bluetooth scan and network search,
  while the list is open. Only printers not saved and clearly printers: a
  Bluetooth name matching a known model or advertising a printer service, a
  network host that answered the ESC/POS status probe.

The picked device is the TO, shown as `MYSELF: <DEVICE>`; the form pages are
gone and the FAX sheet shows the bare sheet, sent with no form.

- **Another machine** is sent through the server to this machine's number with
  `machines: [id]`, kept in SENT marked as a self send.
- **This phone, in the app**: nothing goes to the server. The sheet is drawn
  here with `self: true` (content only), kept on the roll, and printed on the
  one printer picked, on or off (`Machine.printSelf`); a printer that is off is
  connected for the job and let go after. ON SCREEN keeps it on the roll only.
  A NEARBY printer is added first, switched off and not the default, so
  received faxes do not print on it. The sheet reads PRINTED or the printer's
  error, and SEND reads PRINT. Nothing is kept in SENT.
- **This phone, in the share extension**: the extension draws the sheet and
  keeps it on the shared roll. It cannot reach a printer (no Bluetooth central,
  no `Machine`), and the app has no other way to hear from it, so a printer
  job is written to `pending-prints.json` in the app group and the app prints
  it when it next comes to the foreground (`Machine.printPending`). The sheet
  says so.

`FacsimileUITests/MyselfUITests` walks the list with made-up devices and saves
screenshots:

```sh
TEST_RUNNER_FACSIMILE_MYSELF_SHOTS=/path/to/dir \
xcodebuild … test -only-testing:FacsimileUITests/MyselfUITests
```

## Receipts

What the sender sees under a sent sheet after delivery
(docs/plans/2026-12-20-viewed-printed.md, docs/plans/2026-12-29-fax-states.md):

- **SENT lines** read `TO <NAME> <ADDRESS>` and `WAITING FOR RECEIVER`,
  `DELIVERED`, `PRINTED <TIME>`, `SEEN <TIME>` or `ERROR: …`, the time as the print lines give it (`PrintOnce.time`).
  `Machine` asks `GET /api/v1/faxes/{id}/receipts` for a fax whose recipients
  are DELIVERED or PRINTED, or whose report is gone, until every recipient is
  SEEN or the fax is past 99 hours and an hour (`SentStatus` in
  `Shared/SentFaxes.swift`). A recipient never moves back.
- **This machine reports** `viewed` when a received sheet is on the roll with
  the app active for a second, and `printed` when its print job ends printed,
  not unconfirmed (`Facsimile/Receipts.swift`, `ReceiptOutbox`). Each goes to
  `POST /v1/transmissions/{id}/receipt` once the delivery is confirmed; what
  fails is sent again when the app comes to the front. They wait in
  `receipts.json` beside the roll. A MYSELF fax reports nothing.
- **READ RECEIPTS** in the settings sheet, on by default: off, neither is
  recorded and what waits is dropped.

`FACSIMILE_SENT_FIXTURES=1 FACSIMILE_ROLL=sent` shows PRINTED, SEEN,
DELIVERED, UNCLAIMED and WAITING FOR RECEIVER lines; `FACSIMILE_SHOW=setup
FACSIMILE_SETUP_SCROLL=end` the setting.

## Push

`docs/plans/2026-12-14-push.md`. `aps-environment` (`development`) is in
`Facsimile.entitlements` and `remote-notification` in `UIBackgroundModes`.
With a machine claimed, launch and the claim call
`registerForRemoteNotifications`; the token goes to
`PUT /v1/machines/{id}/push` as lowercase hex with `environment` read from
`embedded.mobileprovision` (`sandbox` unless it says `production`), and only
when the machine, token or environment differ from what was last sent
(`Facsimile/Push.swift`). Claiming another machine and `FACSIMILE_RESET`
send `DELETE /v1/machines/{id}/push` first. Notifications are asked for once,
at the claim and never at launch; in the foreground none is shown. When a fax prints (also
from the silent push), `Machine.dismissNotifications` removes the delivered
INCOMING FAX whose `ref` key is that fax's `ref`; if the print wins the race
with the alert's delivery, the alert still arrives. The silent push runs
`Machine.fetchInBackground`, as the background refresh does. A printer that
connects with the app out of the foreground polls the server first (no wait,
at most 3 transmissions) and then prints what is unprinted.

`xcrun simctl push <udid> com.artifact.facsimile payload.apns` shows the alert
(after ALLOW); the simulator refuses a background-only payload, so the silent
push needs a phone.

## Pairing an e-reader

`docs/plans/2026-12-13-reader-pairing.md`. The app never connects to the
reader. The reader's Facsimile plugin shows a QR code for
`https://facsimile.fyi/r/<CODE>`; the app opens that link (and
`facsimile://r/<CODE>`) through the same `onOpenURL` as a person's link, and
asks PAIR THIS E-READER? with the code and the machine's name
(`Facsimile/Reader/ReaderPairView.swift`). PAIR calls
`POST /v1/machines/{id}/reader/pair` with the code as `XXXX-XXXX`, marks the
reader set up and uploads the newest saved fax's page. An unclaimed machine
gets SET UP instead. The E-READER page, from ADD MACHINE
or a paired reader's row in FAX MACHINES, lists the steps and takes
a typed CODE.

- **Codes:** `Facsimile/Reader/ReaderCode.swift`. 8 characters of
  `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`, read in any case with whitespace and
  hyphens dropped; the link must be exactly `/r/<code>`. Tests:
  `ReaderCodeTests`.
- **Local network:** only network printers use it now (raw TCP, which ATS
  does not cover). `NSAllowsLocalNetworking` is for the debug server on
  `http://localhost:8791` and is dropped from Release builds again.

## Claiming a number

Setup is one sheet in two steps. Step 1: NAME and FAX NO., then VERIFY beside
the number, which calls `POST /api/v1/verifications`. The server is not shown:
it is the saved machine's or the default (`FACSIMILE_SERVER` in debug). Step 2:
CODE (six digits, number pad, `textContentType(.oneTimeCode)` so Messages
offers the code), then CLAIM, which calls `POST /api/v1/machines` with the
code. SEND AGAIN waits 30 seconds after each send; BACK goes back to
step 1. CLAIM is beside the field, where the banner of the text does not cover it. Once set up, NAME is a row of its own: changing only it is SAVE (or
return), with no code, which calls `PATCH /api/v1/machines/me` and then keeps
the name the server stored. Faxes sent afterwards are headed with it. Its
messages are `RenameFailure`: `400 bad-name` is A NAME IS 1 TO 32 CHARACTERS.,
`401` THIS MACHINE IS NOT ON THE SERVER. SET IT UP AGAIN., `404`/`405` (a
server from before renaming) THE SERVER CANNOT RENAME MACHINES YET. TRY AGAIN
LATER. The claim's messages (`Facsimile/Claim.swift`):

| Answer | Message |
|---|---|
| 403 `code-rejected` | WRONG OR EXPIRED CODE. CHECK THE TEXT, OR SEND AGAIN. |
| 429 | TOO MANY CODES ASKED FOR THIS FAX NO. TRY AGAIN IN AN HOUR. |
| 503 | CODES CANNOT BE SENT NOW. TRY AGAIN LATER. |
| no connection | NO CONNECTION. TRY AGAIN WHEN THERE IS ONE. |
| 400 `bad-number` | NOT A FAX NO. WRITE IT WITH ITS COUNTRY CODE, E.G. +1 510 555 0142. |

**Email addresses (hidden; developers only).** The server takes an email
address wherever it takes a number (`server/README.md`, "Email addresses").
The app accepts one, without saying so, in FAX NO. at setup and as a typed
recipient in the picker: `PhoneNumber.address(_:region:)` returns an E.164
number or a lower-cased address (checked simply, as the server does). FAX NO.
uses the numbers-and-punctuation keyboard so `@` can be typed; the phone pad
has none. The contact picker lists a contact's email addresses as well as its
numbers, as rows like any other, with no word for them. Under CODE the note
for an address says "SIX DIGITS, SENT TO …" instead of "BY TEXT MESSAGE".
Nothing the user reads mentions email; keep it that way. With the dev code a
debug launch can claim one: `FACSIMILE_SETUP_NUMBER=margot@example.com`.

A machine claimed before codes existed can receive but not send: a send
answered 403 `unverified` shows "NOT SENT. THIS MACHINE'S FAX NO. IS NOT
VERIFIED. CLAIM IT AGAIN WITH A CODE TO SEND."

Logs: `xcrun simctl spawn <udid> log show --last 5m --info --predicate 'subsystem == "com.artifact.facsimile"'`.

## Verified in the Simulator

On iPhone 18 Pro (iOS Simulator) against `npm run dev` in `server/`:
registering as a `phone` machine, receiving one fax of each form (none,
standard, addressed, stamp) and one with a photo, rendering each with the real
`server/public/render` page, confirming `printed` (204 in the server log), and
sending a fax with a photo through the share extension's code
(`FACSIMILE_SEND_TEST`). Every saved PNG was 384 px wide and contained only the
values 0 and 255.

## Not done or not verified

- Universal Links: the entitlement is in place, but iOS checks it only in a
  signed build against a live `/.well-known/apple-app-site-association`. Only
  the `facsimile://` form was opened in the Simulator.
- A link opened before setup, kept until the claim: written, not driven (it
  needs a real claim against a server).
- Sending to `~HANDLE` was not sent to a server; the `to` value is tested.
- A machine claimed before handles has none until the server returns one;
  the app reads `handle` only from the claim, not from a poll.

- The machine's token is kept in a plain file in the app group container, not
  the keychain.
- The `NSAppTransportSecurity` localhost exception is removed from Release
  builds by a build phase; no Release build's Info.plist has been checked for it.
- Nobody has listened to the sounds.
- The share extension was built but not driven from another app's share
  sheet. Its compose view and send code were exercised from the app.
- MYSELF: printing on a real printer, NEARBY with a real scan, sending to
  another machine against a server, and the share extension's hand-off to the
  app (`pending-prints.json`) were not driven. The list, the TO label, the
  hidden FORM, ON SCREEN onto the roll and a printer's error (the Simulator has
  no Bluetooth) were, by `MyselfUITests`.
- ADD PHOTOS on the FAX sheet is driven by
  `TEST_RUNNER_FACSIMILE_PICK_PHOTO=1 xcodebuild … test -only-testing:FacsimileUITests/PhotoPickerUITests`,
  which picks the first photo in the simulator's library and opens its black
  and white preview. No fax with a picked photo has been sent from it.
- The small widget was not seen on a Home Screen; the medium and the large
  were. To place one on the simulator's Home Screen, where alone the glass
  tile is drawn:
  `TEST_RUNNER_FACSIMILE_PLACE_WIDGET=small|medium|large xcodebuild … test-without-building -only-testing:FacsimileUITests/WidgetPlacementUITests/testPlaceWidget`.
  `FACSIMILE_SHOW=widgets` draws the view in the app at three sizes over a
  stand-in for the glass.
- The widget in a tinted Home Screen was not looked at.
- Background refresh (`BGAppRefreshTask`) is registered and scheduled; it has
  not been seen to run. Nor has the silent push (see Push).
