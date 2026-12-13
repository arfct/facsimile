# Background printing on Android

How the Android app prints received faxes while it is closed. Written
2026-12-12 for [issue #42](https://github.com/arfct/facsimile/issues/42). The
iOS side is in [2026-12-12-background-printing.md](2026-12-12-background-printing.md).
Builds on [2026-12-12-receipt-printers.md](2026-12-12-receipt-printers.md).

Nicholas's phone is Android; his printer is a CTP500 "Stone Printer" reached
over Low Energy through the ISSC UART service, speaking ESC/POS.

## The problem

Before this change a fax that came while the app was closed was fetched by
`PollWorker` every 15 minutes and printed only if the BLE connection happened
to work from a plain background worker; a fax that did not print waited until
the app was next opened. Nothing woke the app when the printer was switched on.

## Decisions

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
7. **No activity needed.** `Printer`, `Station` and `FaxStore` are created
   from the application context, and the renderer works without a host view,
   so the service and the worker print with no UI running.
8. **Failure leaves faxes unprinted.** As before: a fax that fails to print
   stays marked and prints, oldest first, the next time the printer connects
   or appears.

## Permissions

`REQUEST_OBSERVE_COMPANION_DEVICE_PRESENCE`,
`REQUEST_COMPANION_START_FOREGROUND_SERVICES_FROM_BACKGROUND`,
`FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_CONNECTED_DEVICE` are install
time permissions. On Android 14 and later a `connectedDevice` foreground
service also needs a granted Bluetooth runtime permission; the app already
asks for `BLUETOOTH_CONNECT` to print at all, and does not start the service
without it. `POST_NOTIFICATIONS` is not asked for: without it the "PRINTING
FAXES" notification is hidden but the service runs.

## Printer page

A row IN THE BACKGROUND reads ON, OFF, or NOT ON THIS PHONE (no companion
device support). When OFF, TURN ON BACKGROUND PRINTING and a note: "WITH IT
ON, A FAX THAT CAME WHILE THE APP WAS CLOSED PRINTS WHEN THE PRINTER IS
SWITCHED ON NEARBY. THE PHONE ASKS TO FIND THE PRINTER: SWITCH IT ON FIRST."

## Limits

- **Classic printers.** The system notices a Classic device only when it
  connects; a Classic printer switched on nearby is not "appeared". Classic
  printers still get the poll's print.
- **Still a 15 minute poll.** A fax that comes while the app is closed is
  fetched by the next `PollWorker` run, not at once; there is no push.
- **Randomised addresses.** Presence is matched on the address saved when the
  printer was picked. The CTP500 advertises a fixed address; a printer that
  rotates its address would not be found.

## Not yet verified

The unit tests cover the pure decisions (`BackgroundPrintingTest`). The
system dialog, presence wake-ups and the foreground service starting from the
background are not exercised on hardware: they need Nicholas's phone and the
Stone Printer. To check: pick the printer, accept the dialog, close the app,
switch the printer off, send a fax, wait for the poll (or `adb shell cmd
jobscheduler run -f com.artifact.facsimile <job>`), confirm it prints; then
with the printer off send another, wait for the poll, switch the printer on,
and confirm it prints within a minute. `adb logcat -s Facsimile.printer`
shows "Printer appeared" and "Background print done".
