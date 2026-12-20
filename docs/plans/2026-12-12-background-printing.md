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

## One phone per printer

Decision (Nicholas, 2026-12-13): a printer is paired with one phone. The iOS
app holds the link while the printer is on and reconnects as soon as it drops,
so a second phone cannot reach a printer an iPhone has. A typical Low Energy
printer takes one connection at a time and stops advertising while connected
(not measured on the Stone Printer). Sharing one printer between phones would
need iOS to release the link after each job and find the printer by a
background scan, which needs the printer to advertise a service UUID.

Sender-drawn sheets (`2026-12-20-sender-drawn-sheets.md`) propose printing
received rows without drawing the fax first.

## How it works

- **iOS:** a standing Bluetooth Low Energy connect to the saved printer that
  iOS keeps pending while the app is suspended (`bluetooth-central`), with
  state restoration so iOS relaunches the app to hand the connection back.
  On connect the app finds the link and dialect and prints what is unprinted,
  under background time. The background refresh prints what its poll brings
  if the printer connects in the refresh's time.
- **Android:** the Companion Device Manager wakes the app when the printer appears; see the Android section below.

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
   printer answers or fails; `onReady` calls `Machine.printUnprinted`, which
   takes its own background time for the whole catch-up, oldest first,
   stopping at the first fax that fails. Each print job also holds background
   time. The 5 s retry after a failure runs under background time too.
5. **Made at launch.** The `Machine` (and with it `PrinterService` and its
   central) is made by an `AppDelegate` in
   `application(_:didFinishLaunchingWithOptions:)`, not by a view, so the
   central exists with its restore identifier when iOS relaunches the app in
   the background.
6. **Background refresh.** A fax saved by any poll is marked unprinted
   *before* it goes to the printer and unmarked once the paper has it, so a
   print cut off by suspension is not lost. After its poll the refresh task
   waits (until 25 s from its start) while a job is going, the printer is
   connecting, or, with faxes unprinted, its standing connect may yet
   complete (`Machine.keepsWaiting`, pure, tested). What has not printed by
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

## Android

How the Android app prints received faxes while it is closed.

Nicholas's phone is Android; his printer is a CTP500 "Stone Printer" reached
over Low Energy through the ISSC UART service, speaking ESC/POS.

### The problem

Before this change a fax that came while the app was closed was fetched by
`PollWorker` every 15 minutes and printed only if the BLE connection happened
to work from a plain background worker; a fax that did not print waited until
the app was next opened. Nothing woke the app when the printer was switched on.

### Decisions

Made by the agent, open to change:

1. **The saved printer is a companion device.** Picking a printer on the
   Printer page also asks `CompanionDeviceManager.associate` for it, with a
   filter on its address (`BluetoothLeDeviceFilter` with a `ScanFilter` for Low
   Energy, `BluetoothDeviceFilter` for Classic) and `setSingleDevice(true)`.
   The system's dialog is shown from the activity through its `IntentSender`.
   The association is asked for before the app connects, since a printer held
   connected stops advertising and the dialog would not find it. For a
   printer saved before this change the Printer page shows TURN ON BACKGROUND
   PRINTING, which lets go of the printer and asks the same way.
2. **One association.** Associations for any other address are removed when
   a printer is associated, and FORGET removes them all (`disassociate`, by id
   from Android 13, by address on Android 12). The id is kept in the
   `companion` preferences; the live list from `getMyAssociations()` is the
   truth.
3. **The system says when the printer appears.** After associating, the app
   calls `startObservingDevicePresence`: with an `ObservingDevicePresenceRequest`
   by association id on Android 16 (API 36), by address before. It asks again
   on every `onResume`, which is harmless. The system then binds
   `PrinterCompanionService` (a `CompanionDeviceService`, guarded by
   `BIND_COMPANION_DEVICE_SERVICE`) and calls `onDeviceAppeared` (Android 12
   by address, 13 to 15 with `AssociationInfo`) or `onDevicePresenceEvent`
   (Android 16, `EVENT_BLE_APPEARED` or `EVENT_BT_CONNECTED`).
4. **Printing runs in a short foreground service.** On appearing, if it is the
   saved printer and faxes wait, `PrintService` starts as a foreground service
   of type `connectedDevice`, connects, prints every waiting fax oldest first,
   lets go of the printer so it advertises again, and stops (3 minute cap). A
   companion app holding `REQUEST_COMPANION_START_FOREGROUND_SERVICES_FROM_BACKGROUND`
   may start one from the background. If the service cannot start, the
   companion service prints itself while the system holds it bound.
5. **Appearances are rate limited.** One appearance per minute starts a print
   (`AppearGate`): a printer at the edge of range, or one that stops and starts
   advertising around a print, reports itself again and again. With nothing
   waiting an appearance does nothing, so it never connects in a loop.
6. **The poll prints what it brought.** `PollWorker` now saves new faxes
   marked unprinted without printing inline; if the poll brought any and a
   printer is saved, it calls `setForeground` with a `connectedDevice`
   `ForegroundInfo` (WorkManager's `SystemForegroundService` is declared with
   that type) and prints them. If going to the foreground fails it prints
   anyway. Faxes left from before are not retried every 15 minutes: they wait
   for the printer to appear.
7. **No activity needed.** `Printer`, `Machine` and `FaxStore` are created
   from the application context, and the renderer works without a host view,
   so the service and the worker print with no UI running.
8. **Failure leaves faxes unprinted.** As before: a fax that fails to print
   stays marked and prints, oldest first, the next time the printer connects
   or appears.

### Permissions

`REQUEST_OBSERVE_COMPANION_DEVICE_PRESENCE`,
`REQUEST_COMPANION_START_FOREGROUND_SERVICES_FROM_BACKGROUND`,
`FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_CONNECTED_DEVICE` are install
time permissions. On Android 14 and later a `connectedDevice` foreground
service also needs a granted Bluetooth runtime permission; the app already
asks for `BLUETOOTH_CONNECT` to print at all, and does not start the service
without it. `POST_NOTIFICATIONS` was not asked for here; push
([2026-12-14-push.md](2026-12-14-push.md), decision 10) now asks for it once
after the machine is claimed. Without it the "PRINTING FAXES" notification is
hidden but the service runs.
The notification now shows the print under way, as a progress notification
([live activities](2026-12-20-live-activities.md), decision 8).

### Printer page

A row IN THE BACKGROUND reads ON, OFF, or NOT ON THIS PHONE (no companion
device support). When OFF, TURN ON BACKGROUND PRINTING and a note: "WITH IT
ON, A FAX THAT CAME WHILE THE APP WAS CLOSED PRINTS WHEN THE PRINTER IS
SWITCHED ON NEARBY. THE PHONE ASKS TO FIND THE PRINTER: SWITCH IT ON FIRST."

### Limits

- **Classic printers.** The system notices a Classic device only when it
  connects; a Classic printer switched on nearby is not "appeared". Classic
  printers still get the poll's print.
- **Still a 15 minute poll.** A fax that comes while the app is closed is
  fetched by the next `PollWorker` run, not at once; there is no push.
  Push ([2026-12-14-push.md](2026-12-14-push.md)) removes this limit once the
  build has a Firebase project.
- **Randomised addresses.** Presence is matched on the address saved when the
  printer was picked. The CTP500 advertises a fixed address; a printer that
  rotates its address would not be found.

### Not yet verified

The unit tests cover the pure decisions (`BackgroundPrintingTest`). The
system dialog, presence wake-ups and the foreground service starting from the
background are not exercised on hardware: they need Nicholas's phone and the
Stone Printer. To check: pick the printer, accept the dialog, close the app,
switch the printer off, send a fax, wait for the poll (or `adb shell cmd
jobscheduler run -f com.artifact.facsimile <job>`), confirm it prints; then
with the printer off send another, wait for the poll, switch the printer on,
and confirm it prints within a minute. `adb logcat -s Facsimile.printer`
shows "Printer appeared" and "Background print done".
