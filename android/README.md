# Facsimile for Android

The Android app: a machine that receives faxes onto a roll of receipt paper,
sends them, a home-screen widget, and a share target. Kotlin, Jetpack Compose,
Glance. Package `com.artifact.facsimile`, minSdk 29.

## Build

```sh
cd android
export JAVA_HOME=$(/usr/libexec/java_home -v 17+)   # any JDK 17 or later
./gradlew assembleDebug testDebugUnitTest lint
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

`app/google-services.json` (the Firebase project, for push) is optional: the
`google-services` plugin is applied only when it exists.

The build copies three things into the app's assets, so they are not
committed twice: `server/public/` (the renderer page), the printer WAVs from
`ios/Facsimile/Sounds/` (made by `tools/sounds.py`) and the fixture faxes from
`ios/Facsimile/Fixtures/`.

## Release builds

`./gradlew bundleRelease` signs with the Play upload key when
`android/keystore/keystore.properties` exists (gitignored, mode 600):
`storeFile=keystore/upload-keystore.jks`, `storePassword`, `keyAlias=upload`,
`keyPassword`. Without it the bundle is unsigned. The key was made on Magritte
on 2026-12-12; its certificate's SHA-256 is
`E6:D4:D6:59:CE:B3:A3:6C:20:33:26:21:69:44:2A:34:15:A2:4A:D5:1F:C0:66:03:84:9D:B0:AC:DE:56:6E:20`.
Play App Signing holds the app signing key, so a lost upload key is reset
through Play Console, not lost with the app.

`versionName` is `MARKETING_VERSION` from `ios/project.yml` with the build
number after it, e.g. `1.0 (130)`, because Android's App info and Play show
`versionName` alone. `versionCode` is the commit count at HEAD
(`git rev-list --count HEAD`, no offset; Primer, "Version and build numbers"),
so a build from `main` rises by one per merged PR and nothing is committed for
a release. `-PversionCode=N` overrides it. `BuildConfig.COMMIT` is the commit
built from. Setup shows both as VERSION, e.g. `0.1 (23) · 0AEFDFC`. A branch's
count isn't ordered against `main`'s, so only `main` is uploaded.

To release, from a clean checkout of `main`:

```sh
scripts/release.sh android --play-latest <N>
```

It refuses uncommitted changes and a commit that isn't on `origin/main`, stops
unless the count is above `<N>`, and writes `dist/facsimile-<version>-<code>.aab`.
There are no Play API credentials on Magritte, so the check against Play is
by hand: `<N>` is the highest version code in Play Console (Test and release >
App bundle explorer), and the upload is in Play Console. `--dry-run` builds
the bundle on a branch or without `--play-latest`, with a warning.

## Server

The default server is `https://facsimile.fyi`. A debug build running on an
emulator (detected at run time from `Build.FINGERPRINT`, `Build.HARDWARE` and
`Build.PRODUCT`) uses `http://10.0.2.2:8791` instead, which is `npm run dev`
on the host. Debug builds show the address in setup so it can be changed.

Cleartext HTTP is allowed in debug builds only, and only to `10.0.2.2`,
`localhost` and `127.0.0.1` (`app/src/debug/res/xml/network_security_config.xml`).

If the app cannot reach `10.0.2.2` on an emulator, forward the port and use
localhost:

```sh
adb reverse tcp:8791 tcp:8791
adb shell am start -n com.artifact.facsimile/.MainActivity -e server http://localhost:8791
```

## How it works

- **Claiming a number.** Setup has two steps on one sheet, as on iOS. Step 1:
  NAME and FAX NO., then VERIFY beside the number (the server is not shown),
  which asks `POST /api/v1/verifications` to text a six-digit code. Step 2: CODE (digits
  only, numeric keyboard, marked as a one-time code for autofill; no SMS
  permission, no SMS Retriever), then CLAIM, which sends it with
  `POST /api/v1/machines`. SEND AGAIN waits 30 seconds after each send
  (`SEND AGAIN IN 27`); BACK goes back to step 1. Once set up,
  changing only NAME is SAVE (or Done on the keyboard), with no code: it calls
  `PATCH /api/v1/machines/me` and keeps the name the server stored, so faxes
  sent afterwards are headed with it; failures are `RenameFailure`, as on iOS. The server's
  answers map to the iOS sheet's messages (`ClaimFailure` in `Claim.kt`):
  `403 code-rejected` and `400 bad-code` are a wrong or expired code, `429`
  too many codes, `503` codes cannot be sent, `400 bad-number` not a fax no.,
  and a network failure no connection. A send answered `403 unverified` (a
  machine claimed before verification) says to claim the number again.
- **Email addresses (hidden).** Anything with an `@` typed as the FAX NO. in
  setup, or as a typed recipient in the FAX view, is taken as an email
  address: checked simply (one `@`, a dotted domain, at most 254 characters)
  and lower-cased, as the server does (`PhoneNumber.address`). The code is then
  mailed rather than texted, and the note under CODE reads
  `SIX DIGITS, SENT TO PAT@EXAMPLE.COM.` No label, placeholder, hint or error
  mentions email; the FAX NO. field's keyboard can type an `@`. The system
  contact picker offers phone numbers only, so a contact's email address is
  typed.
- **Linked numbers.** Once claimed, FAX NUMBER lists the account's FAX NUMBERS
  (docs/plans/2026-12-14-linked-numbers.md): each address in full, the default
  marked DEFAULT, then ADD FAX NUMBER (`NumberSheets.kt`), which takes a fax
  number or address and the code sent to it, with the claim's checks, resend
  clock and messages (`POST /api/v1/verifications`, then
  `POST /api/v1/account/numbers`). An address's page has a DEFAULT switch
  (`PUT /api/v1/account/default`) and REMOVE, asked first
  (`DELETE /api/v1/account/numbers/{number}`). The account (`sendFrom` and the
  numbers, with handles) is kept with the machine's config, read on claim, on
  opening FAX NUMBER and after each change; failures are `AccountFailure`. Faxes
  go out from the default: the cover sheet's FROM and the SENT copy's `from`
  use `sendFrom` and its handle, or the number claimed while the account is not
  known (a server from before, or a config saved before).
- **Receiving.** The machine registers as a `phone` machine 384 dots wide.
  While the app is open it long-polls `/v1/machines/{id}/poll?wait=25`; when
  it is closed a WorkManager job polls every 15 minutes. Each transmission is
  rendered in an off-screen WebView loading the bundled renderer, captured at
  384 dots, thresholded to black and white, saved as a PNG, and confirmed with
  `printed` (or `failed` with a reason).
- **Push.** With a Firebase project in the build (`app/google-services.json`,
  which applies the `google-services` plugin; without it the app builds and
  runs with push off), the app registers its FCM token for the machine with
  `PUT /v1/machines/{id}/push` at launch, after a claim and when the token
  changes, and removes it with `DELETE` before a machine is replaced or reset.
  The server sends a high-priority data message `{ "kind": "fax" }` for each
  send. `FaxMessagingService` hands it to `PrintService` (a `connectedDevice`
  foreground service, which a high-priority message may start from the
  background), which polls, prints what came and posts INCOMING FAX
  (`FROM` the sender's name, else their number, or a count) on the FAXES channel; with no printer to print
  on, an expedited `PollWorker` run polls and notifies. Only faxes still unprinted
  after the run are named; none, no notification. A later print that leaves every
  fax the notification named printed removes it (`FaxNotifications.refresh`).
  Nothing is shown while
  the app is open: the roll shows the fax. Notifications are asked for once
  on Android 13 and later, after the machine is claimed.
  `docs/plans/2026-12-14-push.md`.
- **Printer connect polls first.** When a printer connects or appears with
  the app closed (the companion device, the print service, the worker), the
  app polls the server once without waiting, five transmissions at most,
  before printing what waits, so a fax still on the server prints too. In the
  foreground the long poll already runs, and this poll is skipped.
- **The roll.** Each fax is its own torn piece of paper (teeth 5 dp wide, 3 dp
  deep, top and bottom), 10 dp apart, with a soft shadow, drawn at a whole
  number of pixels per dot with no smoothing. A new fax feeds out of the slot
  row by row, joined to the paper in the slot until it is cut. With animations
  removed in system settings it appears at once.
- **Sounds.** Handshake, motor and cut, played with the assistance-sonification
  usage, and silent unless the ringer is on normal.
- **Widget.** One picture per fax: the print as a torn piece set in 14 dp from
  the edges, with a shadow. Where the width inside the inset allows a whole
  number of pixels per dot it is drawn at the largest one, centred, without
  smoothing; narrower, it is scaled down to fit, smoothed. A sheet that fits
  has bottom teeth and is centred vertically; a longer one starts at the top
  inset and runs off the bottom. The bitmap is
  cropped to the widget's size before it goes to RemoteViews.
  The widget has no background of its own: the wallpaper shows around the
  print.
- **Sending and sharing.** The TO sheet lists MYSELF (the machine's own
  number), saved people and recent recipients, a row for a typed number, and
  CHOOSE A CONTACT, which opens the system's contact picker for a phone number
  (`ACTION_PICK` on `Phone.CONTENT_URI`). The app holds no contacts permission:
  the picker grants read access to the one row chosen, and the app reads its
  name, number and label. A number that will not convert says so and asks for
  it typed. The picked name is kept on the phone with the recent recipients
  once a fax is sent. Numbers become E.164 using the region of the machine's
  own number. Only the number a fax is addressed to leaves the phone. Photos
  are scaled to 576 px wide. The app is a share target for text and images,
  and publishes MYSELF first, then up to three recent recipients, as sharing
  shortcuts, so they appear by name in Android's share sheet.
- **The FAX view.** It fills the screen, inside the status bar, the cutout, the
  navigation bar and the keyboard, and closes with CANCEL or back. The sheet of paper is the compose surface
  (`ComposeSheet.kt`, `CoverPager.kt`), at most 608 dp wide. TO and SEND stay in the bars above it
  and ADD PHOTOS, DRAW and STICKERS in the bar below; the paper between them is a pager of the
  thirteen cover sheets, swiped sideways, and the page shown is the form
  sent. The bar under it has the form's name over a dot per form, and a tap
  on a dot goes to its page (`FormIndicator`). Each page is the form drawn empty by the bundled renderer in
  SD (384 dots), or in HD (576) with HD PREVIEWS on in FAX NUMBER
  (`PreviewDots.kt`), taken when the view opens. The default printer does not
  change it, and what is sent and printed does not follow it. The sheet, its
  photos, the large photo, the roll and the widget fill the width they have and
  are smoothed (`DotFit`), so the paper is the same width in SD and HD. With HD
  PREVIEWS on, a fax scrolled on screen on the roll is drawn again at 576 dots
  by `PrintWidth`; one whose source was not kept stays in SD. The
  fields laid over the form scale with it. The fields are edited where they print: RE on the form's RE row, the message in the
  form's message slot, the check boxes ticked by a tap (sent as
  `data-checks`), and a tap where the recipient prints opens TO. The renderer
  page reports where those slots are (`SheetFields.PROBE`), and the sheet is
  cut at the message so the rest of the form moves down as the message
  grows. What is typed, ticked and attached is the same on every page. A
  form is drawn again only when the recipient or a check box changes, so
  typing never waits on the renderer. Photos stack under the message in the
  order they print, the sheet's full width, dithered by their chosen method
  at the sheet's width; a photo just added scrolls into view, a tap
  opens it large and a long press offers CROP and REMOVE. CROP (also in the
  large photo's bar) picks a ratio (ORIGINAL, 1:1, 4:3, 3:4, 16:9, 9:16),
  pinch zooms 1 to 3 and drags the photo under the frame; the crop is cut
  on the phone from the photo decoded at up to 1728 pixels wide and scaled
  to 576 wide, so the send, the preview and a print on this phone all take
  the cropped photo (`docs/plans/2026-12-19-photo-crop.md`). The paper takes the room the
  keyboard leaves (`safeDrawingPadding`), and the field being typed in scrolls clear
  of the keyboard with SEND still in the bar above. The inline text is set
  in the renderer's faces (`res/font`, Roboto Flex and Roboto Mono) and is a
  close match to the print, not the print itself: the receiving machine
  renders the fax.
- **Sending.** SEND closes the FAX view and the line dials the number. What is
  written is in a `Composer`, and `Machine` sends it, so a turn of the phone
  does not stop it. Once sent, the roll goes to SENT and the fax comes out of the slot
  at the printer's pace, or at once with animations off. A fax not sent opens
  the view again as it was, with what went wrong, once no other sheet is open.
  The share target and PRINT on this phone keep the view open and show how it
  went there.
- **Drawing and stickers** (`docs/plans/2026-12-30-draw-and-stickers.md`). A
  stylus draws on the sheet at once and never scrolls, pages or writes in a
  field; its button or its other end erases, and a hand resting on the screen
  does nothing. DRAW lets a finger draw, with PEN 1, PEN 2, WHITEOUT,
  UNDO and DONE in the bar, and two fingers scroll. A stylus's eraser takes
  whole strokes. STICKERS puts one on the sheet: one finger
  moves it, two scale and turn it, a tap selects it and shows REMOVE. TalkBack
  has the same as actions on each sticker. The touches are in `SheetMarks.kt`,
  the marks and their undo in `Marks.kt`, in sheet widths. `MarksLayer.kt` draws them as one
  PNG 1152 pixels wide, in four grays on a clear ground, sent as the last
  photo of the cover (`data-layer`). Over an attached fax it takes one of the 8
  photos. The stickers are `stickers/` at the root of the repo, bundled by
  `bundleStickers`, or the private Magic Cap ones once `scripts/fetch-stickers.sh` has run; with none in `stickers.json` there is no STICKERS button.
- **Forward and send again.** FORWARD on a received fax and SEND AGAIN on a
  sent one open the FAX view with that fax attached (`AttachedFax.kt`,
  docs/plans/2026-12-29-forward-and-resend.md). FORWARD is offered while the
  fax's source is kept with all its photos and it is not printing, and TO
  starts empty. SEND AGAIN is offered in every delivery state while the HTML
  and photos are in `SentStore`, and TO starts as the first recipient. The
  attached fax is locked and drawn as it will print now. ADD COVER puts the
  usual forms, fields and photos over it, on the first form after NONE, with
  the attached fax under it on the same paper; REMOVE COVER keeps what was
  typed. NONE with nothing typed, no photo and nothing drawn is no cover. A cover takes up to
  4 photos, and no more than 8 less the attached fax's and the drawing.
  SEND AGAIN with no cover posts the kept HTML and photo bytes unchanged. Any
  other builds the payload in `AttachedPayload.kt`: the cover's article or an
  empty one, then the attached faxes, read from their HTML and written again
  from the server's allowlist, at most 4 articles of 16 KB each. Photos go up
  unchanged with their own types under new IDs, and SENT keeps the whole
  payload, so a forward can be sent again. `docs/fixtures/forward` has the
  cases iOS and Android both test.
- **Myself.** A fax to one of the account's own addresses prints the content
  alone: no TTI header and no form, so the FAX view shows one bare sheet,
  written on in place like a form's page, and no pager
  (`docs/plans/2026-12-19-print-to-myself.md`). MYSELF, picked in the TO sheet
  or from the share sheet's MYSELF shortcut, opens a device list rather than
  guessing a device. The TO row then reads `MYSELF: <DEVICE>`:
  - THIS PHONE lists ON SCREEN and every printer in MACHINES, on or off. The
    fax is drawn on the phone with the bundled renderer and kept on the roll.
    It is then printed on that one printer, or on none for ON SCREEN. Nothing
    goes to the server and nothing is kept in SENT. The sheet shows PRINTED,
    or the printer's error.
  - OTHER MACHINES are the account's other machines
    (`GET /api/v1/account/machines`). The fax goes through the server to that
    machine alone (`machines: [id]`) and is kept in SENT.
  - NEARBY lists printers found while the list is open, as ADD MACHINE finds
    them (Bluetooth and network, with the same permissions), that are not yet
    in MACHINES. A Bluetooth device counts when it is a known model or
    advertises a printer service; a name that only sounds like a printer
    does not. A network host counts when it answered the status probe. A
    printer picked from NEARBY joins MACHINES switched off and never becomes
    the default. The scan stops when the list closes.

  ```sh
  adb shell am start -n com.artifact.facsimile/.MainActivity \
    -e fake_machine 1 -e fake_printers 1 -e fake_machines 1 \
    -e found '+GB03,M02 Pro,Office Printer,net:10.0.5.36' -e show myself
  ```
- **Links to a person.** `https://facsimile.fyi/to/<HANDLE>/<NAME>` (an App
  Link with `autoVerify`, which needs `/.well-known/assetlinks.json` live on
  facsimile.fyi) and `facsimile://to/<HANDLE>/<NAME>` open the add sheet over
  the roll: NAME, the handle in small type, ADD and FAX. `DeepLink.kt` parses
  them case-insensitively (I and L read as 1, O as 0; names cut to 32
  characters), against `docs/fixtures/deep-links.json`, which the iOS tests
  read too. Another kind or a bad handle just opens the app. A link opened
  before setup is kept and opens once the machine is claimed. Saved people are
  `people.json` in the app's storage and the PEOPLE section of the recipient
  picker; a fax to one is sent to `~HANDLE`. Long press on a fax whose sender
  has a handle offers REPLY and ADD SENDER, in one menu with FORWARD (below),
  PRINT when a printer is attached and DELETE last, in red. On SENT a long press offers
  SEND AGAIN (below), PRINT (a printer attached and the sheet drawn) and DELETE
  (docs/plans/2026-12-21-print-and-delete.md). DELETE acts at once: the fax
  and its files go, with a print job waiting for it and a receipt not yet
  sent; it is not offered while the fax is printing. A sent fax with a
  recipient not final, or within the 99-hour hold, is deleted on the server
  too (`DELETE /api/v1/faxes/{id}`, `SentDeletes.kt`); one that fails is kept
  in the `sent-deletes` preferences and tried again on the next poll or
  resume, until the server answers `200` or `404` or the hold is over. To
  see the menus:

  ```sh
  adb shell am start -n com.artifact.facsimile/.MainActivity \
    -e reset 1 -e fake_machine 1 -e fake_printers 1 -e sent_fixtures 1 -e roll sent
  adb shell input swipe 540 1000 540 1000 1500   # long press
  ```

  ```sh
  adb shell am start -a android.intent.action.VIEW -d 'facsimile://to/7K3M9QXA2F/MARGOT'
  ```
- **E-reader.** ADD MACHINE > ADD CROSSPOINT E-READER pairs a CrossPoint reader, which then
  shows the newest fax each time it sleeps
  (`docs/plans/2026-12-13-reader-pairing.md`). The sheet lists the steps (copy
  the plugin, from DOWNLOAD THE PLUGIN, to `/plugins/facsimile/`; turn on
  plugins and the custom sleep screen; open Home > Plugins > Facsimile) and
  takes the code the reader shows in CODE, with PAIR; REMOVE forgets a paired
  reader. The reader's QR opens `https://facsimile.fyi/r/<CODE>` (or
  `facsimile://r/<CODE>`), which asks PAIR THIS E-READER? `ReaderCode.kt`
  reads codes in any case, spaces and hyphens ignored. The phone never
  connects to the reader: it approves the code with the server, then uploads
  a page after each fax (`Reader.kt`).

  ```sh
  adb shell am start -a android.intent.action.VIEW -d 'https://facsimile.fyi/r/ABCD-EFGH' com.artifact.facsimile
  ```
- **Token.** Encrypted with an AES-GCM key held in the Android Keystore, never
  in a plain file. (EncryptedSharedPreferences is deprecated; this is the same
  idea without the library.)
- **Receipt printer.** MACHINE > PRINTER attaches one CTP500 per phone
  (`Printer.kt`). Low Energy printers are found by scanning and speak the cat
  dialect (service AE30 or AF30, MTU 247, the printer's pause and resume
  honoured). A Classic printer is paired in Bluetooth settings first, then
  listed; over RFCOMM it is asked the cat state request twice (1.5 s, 2.5 s)
  and taken for ESC/POS if it stays silent. Each fax received is printed once,
  on the nearest printer that prints faxes (`PrintOnce.kt`,
  docs/plans/2026-12-19-print-once-nearest.md); a line under the fax on the
  roll says where its print stands, and one that did not print is tried
  again, oldest first. A long press on a fax offers PRINT, on either roll, with
  the printer it would go to under it, and PRINT TO…, with more than one printer
  or the only one off, lists each to print on that one alone
  (docs/plans/2026-12-29-print-to-menu.md): a
  sent fax is drawn again at the printer's width from its kept HTML and JPEGs
  and joins the same queue, keyed by its id. The
  encoders (`CatProtocol.kt`, `EscPos.kt`) are ported from
  [CTP500-Print-Server](https://github.com/jamesccupps/CTP500-Print-Server)
  (MIT) and tested byte for byte against `tools/printer-fixtures`. Bluetooth
  permissions are asked the first time SCAN is tapped; scanning does not use
  location.
- **Receipts** (docs/plans/2026-12-20-viewed-printed.md,
  docs/plans/2026-12-29-fax-states.md). A sent fax's line
  reads `DELIVERED`, `PRINTED <TIME>` or `SEEN <TIME>` from
  `GET /api/v1/faxes/{id}/receipts` (`SentStatus.applyingReceipts`). This
  machine reports `viewed` when a received sheet is on screen with the app
  resumed for a second, and `printed` when its print job ends printed,
  not unconfirmed (`Receipts.kt`, `ReceiptOutbox`), to
  `POST /v1/transmissions/{id}/receipt` once the delivery is confirmed; what
  waits is kept in the `receipts` preferences and sent again on resume.
  READ RECEIPTS in the setup sheet, on by default, turns both off. A MYSELF fax
  reports nothing.

## Debug hooks

Debug builds only. Pass them as string extras to `MainActivity`; they are the
Android form of the iOS app's `FACSIMILE_*` environment variables.

```sh
adb shell am start -n com.artifact.facsimile/.MainActivity \
  -e reset 1 -e name MARGOT -e number +15105550142 -e server http://10.0.2.2:8791
```

| Extra | Does |
|---|---|
| `reset=1` | Forget the machine, every saved fax and the recent recipients. |
| `server=URL` | The server to register with. |
| `name=…` `number=…` | Ask for a code for this number (or address), claim it with `code`, and skip setup. |
| `code=DIGITS` | The code to claim with. On an emulator it defaults to `000000`, the `VERIFY_DEV_CODE` of a local Worker (`server/.dev.vars.example`); on a device it must be given. |
| `skip_setup=1` | Do not open setup when there is no machine. |
| `fake_machine=1` | Take a made-up claimed machine without the server, for screens (sending fails). |
| `fake_numbers=1` | Give the machine (a made-up one if none is claimed) a made-up account of three addresses: an email address, the default, and two phone numbers. ADD FAX NUMBER, DEFAULT and REMOVE then change it on the phone, without the server. |
| `compose_photos=N` | Open the FAX view with N sample photos attached (at most 4). |
| `compose_preview=N` | With `compose_photos`, open photo N (from 1) large, on the page of its dither method. |
| `compose_dither=NAME` | The sample photos' dither method: `von-b` (the default), `atkinson`, `dbs`, `floyd-steinberg`, `bayer`, `halftone` or `threshold`. |
| `compose_levels=1` | The sample photos' AUTO LEVELS on. |
| `compose_contrast=1` | The sample photos' HIGH CONTRAST on. |
| `compose_ratio=RATIO` | The sample photos' crop ratio, centred: `original` (the default), `1:1`, `4:3`, `3:4`, `16:9` or `9:16`. |
| `compose_zoom=Z` | The sample photos' crop zoom, 1 (the default) to 3. |
| `compose_crop=N` | With `compose_photos`, open photo N (from 1) on the CROP screen. |
| `fixtures=1` | Put the bundled fixture faxes on the roll. |
| `render_samples=1` | Render the renderer page's own samples onto the roll. |
| `print_fixture=1` | Print a fixture a few seconds after launch (for the animation). |
| `send_test=NUMBER` | Send a test fax with a photo to NUMBER through the send path. |
| `pin_widget=1` | Ask the launcher to add the widget (shows the system dialog). |
| `unprinted=1` | Mark the newest fax not printed. |
| `net_printer=HOST:PORT` | Add a network NT-861 at that address, first and the default. For a stand-in printer on this Mac: `adb reverse tcp:PORT tcp:PORT`, then `127.0.0.1:PORT`. |
| `net_test=1` | With `net_printer`, print a test sheet on it. |
| `on_screen=1` | Make ON SCREEN the default machine (after `fake_printers` or `net_printer`). |
| `net_found=HOST:PORT` | Run ADD MACHINE's network search on that host only. |
| `found=P1-85F9,+GB03,AirPods` | Fill ADD MACHINE's NEARBY list with made-up devices; `+` marks one that advertises a printer service. |

| `form=RAW` | Open the FAX view on that cover sheet (`standard`, `stamp`, … `FaxForm.raw`). |
| `re=…` `message=…` | Fill the FAX view's RE line and message. |
| `to=NUMBER` `to_name=…` | Open the FAX view to that recipient. |
| `send_again=N` | Open the FAX view with sent fax N (from 1, oldest first) attached, as SEND AGAIN does. For made-up ones, launch with `sent_fixtures=1` too (the second is to `fake_machine`'s own handle, so it draws as a self send). |
| `forward=N` | Open the FAX view with received fax N (from 1, oldest first) attached, as FORWARD does. |
| `cover=1` | With `send_again` or `forward`, open with the cover on. |
| `form_swipe=0.5` | Leave the FAX view's FORM pager that far towards the next page, as if held mid-swipe. |
| `show=setup\|compose\|widgets\|widgets_short\|machine\|add_machine\|reader\|number\|add_number` | Open FAX NUMBER (setup, the FAX NUMBERS and the MACHINES lists), the FAX view, the widget at three sizes (`widgets_short`: with the top 160 rows of the latest fax, a sheet that fits), the first printer's page (`printer` too), ADD MACHINE, the e-reader, the page of the first address that is not the default (`number`), or ADD NUMBER (`add_number`). |

A local Worker with `VERIFY_DEV_CODE=000000` in `server/.dev.vars` sends no
text or mail and accepts that code, so automated launches on an emulator work
as before:

```sh
adb reverse tcp:8791 tcp:8791
adb shell am start -n com.artifact.facsimile/.MainActivity \
  -e reset 1 -e name MARGOT -e number +15105550142 -e server http://localhost:8791
```

Share target, as the share sheet would call it:

```sh
adb shell am start -a android.intent.action.SEND -t text/plain \
  --es android.intent.extra.TEXT 'hello' -n com.artifact.facsimile/.ShareActivity
```

Logs are tagged `Facsimile.*`: `adb logcat | grep Facsimile`.
