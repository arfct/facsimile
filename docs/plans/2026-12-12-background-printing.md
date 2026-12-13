# Background printing

Printing received faxes on the saved receipt printer when it connects, with
the app in the background. Tracked in
[issue #42](https://github.com/arfct/facsimile/issues/42). Follows
[receipt printers](2026-12-12-receipt-printers.md) and
[guaranteed delivery](2026-12-12-guaranteed-delivery.md).

## Goal

A fax that comes while the printer is off, out of range or the app is not
in front prints by itself when the printer turns on. Nothing to open, nothing
to tap. A fax that cannot print stays unprinted on the roll, as before, and
prints on the next connect.

## How it works

- **iOS:** a standing Bluetooth Low Energy connect to the saved printer that
  iOS keeps pending while the app is suspended (`bluetooth-central`), with
  state restoration so iOS relaunches the app to hand the connection back.
  On connect the app finds the link and dialect and prints what is unprinted,
  under background time. The background refresh prints what its poll brings
  if the printer connects in the refresh's time.
- **Android:** see the Android section below.

## iOS

### What changed

1. **`bluetooth-central`** joins `fetch` in `UIBackgroundModes`
   (`ios/project.yml`).
2. **State restoration.** `PrinterService` makes its `CBCentralManager` with
   `CBCentralManagerOptionRestoreIdentifierKey` (`com.artifact.facsimile.printer`).
   `willRestoreState` takes back the saved printer's peripheral if it is
   connected or connecting, sets the delegate, and lets go of any other
   restored peripheral once Bluetooth is on (`PrinterService.restore`, pure,
   tested). `centralManagerDidUpdateState` then resumes it: connected, the
   services and characteristics are discovered again and the dialect asked
   (a link that is already subscribed is asked directly, as iOS may not call
   back); connecting, its pending connect carries on; otherwise a fresh
   standing connect.
3. **Standing connect.** Whenever a printer is saved and not connected
   (launch, Bluetooth on, disconnect, restore, after a failure),
   `central.connect` is called on the peripheral from
   `retrievePeripherals(withIdentifiers:)` with no timeout. iOS completes it
   when the printer turns on or comes in range, app suspended or not.
   **Decision:** the link is never closed for being idle (the app had no idle
   close, and none is added): the printer stays connected while on and in
   range, and a disconnect immediately becomes a pending connect again.
   `CBConnectPeripheralOptionNotifyOnConnectionKey` is not used: printing is
   the notice.
4. **Printing on connect.** `didConnect` takes background time
   (`BackgroundWork`, wrapping `UIApplication.beginBackgroundTask`) until the
   printer answers or fails; `onReady` calls `Station.printUnprinted`, which
   takes its own background time for the whole catch-up, oldest first,
   stopping at the first fax that fails. Each print job also holds background
   time. The 5 s retry after a failure runs under background time too.
5. **Made at launch.** The `Station` (and with it `PrinterService` and its
   central) is made by an `AppDelegate` in
   `application(_:didFinishLaunchingWithOptions:)`, not by a view, so the
   central exists with its restore identifier when iOS relaunches the app in
   the background.
6. **Background refresh.** A fax saved by any poll is marked unprinted
   *before* it goes to the printer and unmarked once the paper has it, so a
   print cut off by suspension is not lost. After its poll the refresh task
   waits (until 25 s from its start) while a job is going, the printer is
   connecting, or, with faxes unprinted, its standing connect may yet
   complete (`Station.keepsWaiting`, pure, tested). What has not printed by
   then stays unprinted and prints on the next connect.
7. **Printer page.** Under the saved printer: "FAXES THAT COME WHILE IT IS
   OFF PRINT WHEN IT TURNS ON, WITH FACSIMILE IN THE BACKGROUND TOO."

Nicholas's CTP500 ("Stone Printer") is reached over the ISSC UART and
speaks ESC/POS; on a background connect the dialect is detected again (two
cat-dialect questions, about 4 s, then ESC/POS) before printing.

### Verified

- `xcodegen generate`; unit tests (`FacsimileTests`) pass on the iPhone
  simulator, including `BackgroundPrintingTests` for the restore decision,
  what prints on connect, and how long a refresh waits.
- A Debug device build (`generic/platform=iOS`) succeeds.

### Not verified

- A real background wake: the printer turning on while the app is suspended,
  iOS completing the pending connect and the fax printing. Needs the
  hardware (Nicholas's CTP500) and a phone; the simulator has no Bluetooth.
- A relaunch for state restoration (after iOS ends the app under memory
  pressure). To test: with the printer off, end the app the way iOS does
  (for example a debug-only `kill(getpid(), SIGKILL)`; a swipe-away in the
  app switcher does not count), then turn the printer on and watch the
  `printer` log category in Console.
- That the background refresh's ~30 s is enough to connect, detect and print
  a long fax over ESC/POS at 5.6 kB/s.
- iOS does not relaunch an app the user swiped away; until it is opened
  again, faxes print only when it is.
