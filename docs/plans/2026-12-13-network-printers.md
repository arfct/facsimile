# Network printers (raw TCP 9100)

Nicholas: "check the NETUM notes on main - it should be possible to do via
network." devices/netum-nt-861/README.md records what the NT-861 does on
Ethernet: raw ESC/POS on TCP 9100, the same bytes as USB; `DLE EOT 1`
(`10 04 01`) answers `16` (online) at once; `GS I 66` and `GS I 67` answer
`ZYWELL` and `P80-Serials`; a 576-dot `GS v 0` job of 15,858 bytes printed.
It does not announce itself over Bonjour; its address comes from DHCP
(10.0.5.35 on his network), 192.168.1.100 when there is none. No password.
Port 80 is its settings page; port 4000 is unknown and gets nothing from us.

Follows docs/plans/2026-12-13-fast-multi-printer.md (machines, the default,
ROTATE, stored bands, the job log line).

## The transport

A third transport beside Low Energy and Classic: **NETWORK**, an address
`host:port` (port 9100 unless given).

- **One connection per job.** Open, check, write the whole job, close. A new
  connection after any error. The printer restarts after a settings command
  and a held socket would go stale; a fresh one costs a round trip.
- **Connect timeout** 4 s for a job, 0.6 s a host in the search.
- **IPP before 9100** (#140): the status question itself, `10 04 01`, prints
  as a page of garbage on a standard laser or inkjet printer's 9100, so
  before any byte goes to 9100 (search, ADD, check, job) the host is asked
  over IPP: an IPP/1.1 Get-Printer-Attributes POST to
  `http://HOST:631/ipp/print` for `printer-make-and-model` and
  `document-format-supported`, encoded and decoded by hand (`Ipp.kt`,
  `Ipp.swift`), 1 s for connect and reply. **successful-ok** with any of
  `application/pdf`, `application/postscript`, `application/vnd.hp-PCL`,
  `application/vnd.hp-PCLXL`, `image/pwg-raster`, `image/urf` or
  `application/PCLm` is a **standard printer**: nothing is sent to (nor
  connected on) 9100; the search leaves it out, ADD refuses it, a job throws
  **NOT A RECEIPT PRINTER** and the fax stays queued. A make and model with
  both `EPSON` and `TM-` is a receipt printer whatever it answers. Anything
  else (631 closed, no reply in time, an HTTP or IPP error, a reply that does
  not parse) goes on to 9100 as before. A host that answered is remembered
  for the app's run, so a job does not ask again; one that did not is asked
  each time (a refused 631 costs a round trip). Measured 2026-12-20: an HP
  Color LaserJet M553 answers successful-ok, `HP Color LaserJet M553`,
  PCL/PCLXL/PostScript/PDF/URF/PWG raster/PCLm (chunked HTTP; the reply is a
  test fixture); the Epson TM-m30III has 631 open but answers
  server-error-version-not-supported to every IPP version; the NT-861 has no
  631.
- **Status before a job**: `10 04 01`, read for 1,500 ms. The reply byte is
  Epson's printer status (`0xx1xx10`): bit 3 (`08`) set is **OFFLINE** (cover
  open, paper out, error) and the job is not sent; clear is **ONLINE**. No
  reply in time: `GS I 66` is asked; a reply to that sends the job and the
  status says **NO STATUS**. No reply to either: **NOT A RECEIPT PRINTER**,
  not sent, the fax stays queued. A standard laser or inkjet printer takes
  raw jobs on 9100 too, answers neither, and prints ESC/POS as pages of text
  (arfct/facsimile#140). No connection: **OFFLINE**, not sent, the fax
  stays in that printer's queue as for a Bluetooth printer out of range.
- **The job**: exactly the bytes the printer's profile gets over Bluetooth
  (`RasterJobs`): for the NT-861 `ESC @`, the image at 576 dots as stored
  bands (`GS ( L`, STORE THEN PRINT on) or `GS v 0` (off), `ESC d 3`,
  `GS V B 0`. TCP paces itself: one stream write, no chunk pauses of our own,
  XON/XOFF still honoured if the printer sends them.
- **Log**: the existing line with path `network`, e.g.
  `Job NT-861: 15858 bytes, 232 rows, stored-bands, network, 0.31 s, 51.2 KB/s`.

## Android 17: local network permission

An app that targets API 37 reaches nothing on the local network without the
runtime permission `android.permission.ACCESS_LOCAL_NETWORK` (Nearby devices
group); connects fail with EPERM. An update does not grant it from Bluetooth's
grants. `LocalNetwork.kt` asks for it before SEARCH NETWORK, ADD, CHECK and
PRINT TEST SHEET on a network printer; refused, those sheets say NO ACCESS TO
THE LOCAL NETWORK. ALLOW NEARBY DEVICES FOR FACSIMILE IN SETTINGS. with
SETTINGS. A job or check without it fails at once with that status, not a
connect timeout. A loopback stand-in (`adb reverse`) needs no permission.

## Models

- `GS I 66` (maker) contains `ZYWELL` or `GS I 67` (model) contains `P80`:
  the **NT-861** profile (576 dots, stored bands on, ROTATE off).
- Anything else on 9100 that answers `DLE EOT 1` or `GS I`: **ESC/POS
  80MM**, a new generic profile: 576 dots, `GS v 0`, cut, ROTATE off. There is no width
  setting in either app, so the width is not changeable; a 58 mm printer
  would need one (not built).
- Replies to `GS I` are read for 800 ms; Epson wraps them as `_` text `NUL`,
  others send bare text. Both parse.

## Adding one

ADD MACHINE has two sections: **NEARBY** (the Bluetooth search, unchanged)
and **NETWORK**:

- **SEARCH NETWORK**: the phone's Wi-Fi IPv4 address and its /24 (every
  `a.b.c.1`–`a.b.c.254` but the phone's own), 64 at a time: IPP on 631
  first (0.6 s to connect) and a standard printer is left out with nothing
  sent to its 9100 (#140), then TCP 9100, 0.6 s (about 5 s for the subnet).
  Each host that connects is asked
  `GS I 66`/`67`; one that answers neither that nor the status is left out
  (#140), the rest are listed as `NT-861 · 10.0.5.35` or
  `ESC/POS PRINTER · 10.0.5.40`. Nothing but the IPP question goes to any other port. No Wi-Fi:
  `CONNECT TO WI-FI TO SEARCH.`
- **ADDRESS**: a field for a host or IP with an optional `:port`, then
  **ADD**. The address is asked as the search asks; a printer that does not
  connect is not added (`NO PRINTER AT 10.0.5.35:9100.`), nor one that
  connects but answers nothing (`… DID NOT ANSWER AS A RECEIPT PRINTER.`),
  nor one that says over IPP it is a standard printer (`10.0.1.120:9100 IS A
  STANDARD PRINTER (HP COLOR LASERJET M553). FACSIMILE PRINTS ON RECEIPT
  PRINTERS ONLY.`), which gets nothing on 9100.

## The machine page

For a network printer: DEFAULT, ALSO PRINTS FAXES, MODEL, **CONNECTION
NETWORK**, **ADDRESS** (editable; the queue and default follow it),
**STATUS** (ONLINE / OFFLINE / NO STATUS / CHECKING / PRINTING, with
WAITING counts as before), ROTATE (off for the NT-861), STORE THEN PRINT
(NT-861), MAKE DEFAULT, **CHECK**, PRINT TEST SHEET, REMOVE. Android's
companion-device background printing does not apply to a network printer
and is not offered.

## Persistence

- Android: `PrinterTransport.NETWORK`; the printer's `address` is
  `host:port`. The book already stores `transport` (missing: LE), so old
  lists decode unchanged. Changing the address renames the queue and the
  default.
- iOS: `PrinterChoice` gains `transport` (`ble` when missing) and `address`
  (nil for Bluetooth). Old JSON decodes to Bluetooth printers as before.

## Background

- **Android**: printing goes through `Printer`, whatever started it. The
  foreground poll prints at once; the WorkManager poll (`PollWorker`, every
  15 min or so) and `PrintService` print what waits. Their Bluetooth gates
  now skip only Bluetooth printers: with Bluetooth off or not allowed a
  network printer still prints. Raw sockets need only `INTERNET` (already
  there); no cleartext rules apply to sockets. `ACCESS_NETWORK_STATE` is
  added to find the Wi-Fi address for the search. The companion-device wake
  (a printer appearing) is Bluetooth only: nothing wakes the app when a
  network printer comes on; what waits prints on the next poll or opening.
- **iOS**: no Bluetooth-style relaunch exists for a socket. A network
  printer prints while the app runs, in the ~30 s of background time each
  print already takes (`BackgroundWork`), and in a background app refresh
  (poll then `finishPrinting`, 25 s), which iOS schedules when it likes.
  Nothing else wakes the app (there is no push). A fax that came while
  suspended prints at the next refresh or opening. Network printers are
  checked on launch and on coming to the foreground; one ONLINE prints its
  queue.
- **iOS local network permission**: `NSLocalNetworkUsageDescription` now
  names printers too. The first connection to a LAN address raises the
  prompt; denied, connections wait with `localNetworkDenied`, reported as
  `FACSIMILE MAY NOT USE THE LOCAL NETWORK. ALLOW IT IN SETTINGS.` on the
  page and in ADD MACHINE.

## Tests

Both apps: job framing through the network transport against a local test
TCP server (byte-exact: one connection per job receives `10 04 01`, answers
`16`, then exactly the profile's job; OFFLINE `1E` gets nothing after the
question); status parse (`16`
online, `1E` offline, empty none); identity parse (`_ZYWELL\0`,
`P80-Serials`); subnet enumeration (254 hosts, own excluded, non-/24 masks
clamp to the /24); address parse (`host`, `host:9101`, bad ports); book
round trip and old JSON without `transport`.

End to end on this Mac: a Python stand-in printer on 127.0.0.1 (answers
status and `GS I`, saves what it gets); the Simulator adds it by address and
prints the test sheet. The real NT-861 (10.0.5.35, Nicholas's network) is
not reachable from here: printing on it is unverified.

Result: the Simulator's test sheet arrived as 25,112 bytes (`10 04 01`, then
a 25,109-byte job starting `1B 40`, stored bands; log line `Job NT-861: 25109
bytes, 232 rows, stored-bands, network`), both through FACSIMILE_NET_PRINTER
and through ADD's probe-then-add (FACSIMILE_NET_ADD). The Android emulator
printed 32,475 bytes the same way, through `adb reverse` to the stand-in: the
emulator drops the app's own connections to 10.0.2.2 (its server poll too),
while the shell's go through.
