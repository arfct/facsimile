# NETUM NT-861

An 80mm ESC/POS receipt printer with a cutter, running ZYWELL firmware
that reports itself as an Epson TM-m30II. Its beeps are four settings,
each one command; all four were turned off on Nicholas's unit on
2026-12-13, two of them confirmed on the self-test page. It can be
reached over USB, Bluetooth and Ethernet on port 9100. The values in
[`profile.json`](profile.json) come from that unit, its self-test pages,
its web page, and the maker's Windows setting tool.

## It is a ZYWELL P80 that presents Epson's IDs

| Source | Says |
|---|---|
| Label and box | NETUM NT-861 |
| USB descriptor | Vendor `04b8` (Seiko Epson), product `0e20`, `EPSON TM-m30-ii` |
| IEEE 1284 device ID | `MFG:EPSON;CMD:ESC/POS;MDL:TM-m30-ii;…;CID:EpsonTM00001003` |
| `GS I 66` / `GS I 67` | `ZYWELL` / `P80-Serials` |
| `GS I 65` and self-test | Firmware `2.61ER1_hwv30`, modified 2026/03/16 |
| Bluetooth name | `TM-m30III`, PIN `0000` (exactly that; a real Epson is `TM-m30III_xxxxxx`, docs/plans/2026-12-18-epson-tm-m30iii.md) |

Epson's own commands for settings do not work on it: `GS ( A` (print the
settings page) printed nothing. Its settings commands are the ZYWELL ones
below. Self-test: hold FEED while switching on; FEED again prints the
second page.

## Settings are `1F 1B 1F` commands, and the printer restarts after each

Every settings command starts `1F 1B 1F` and a function byte. After each
one the printer drops off USB and Bluetooth, restarts, and was back on
USB within 5 seconds every time it was timed. The settings it was sent
survived a power cycle.

| Command | Function | Self-test line | Factory | State on 2026-12-13 |
|---|---|---|---|---|
| `cutterAlarm` | `E0` | Cutter with Alarm | Yes, 4,2,3 | Off, shown as `No` |
| `idleAlarm` | `E2` | Cutter idle Alarm | Yes, 10,3,25 | Off, shown as `No` |
| `intelligentAlarm` | `BC 13 14` | none | not known | Beep off, LED off (`00`, sent over port 9100; restarted and back in 5.7 s); not shown anywhere |
| `dipSwitches` | `BF` | Beeper enable and four others | `0A` | `08` sent (beeper off); Nicholas: "I think master beeper worked" |
| `density` | `13 14` | Density Level | 5 | Not sent |

The printer sends no reply to a settings command, so a sender checks
`DLE EOT 1` first, sends one command, waits for the printer to come back,
and checks again before the next. Two commands sent back to back lose the
second: on 2026-12-13 the idle alarm command was queued in macOS's print
queue behind the cutter alarm command, the printer restarted, and the
queue held it until it was cancelled.

Status replies over USB came later than one read of 300 to 400 ms: reads
of 1500 ms caught them. The online reply was `16` each time.

## On the network it takes raw ESC/POS on port 9100 and serves an open web page

With an Ethernet cable in, the printer took an address from DHCP
(`10.0.5.35` on 2026-12-13) and has three TCP ports open: 80, 4000 and 9100. It does not
announce itself over Bonjour, so a phone has to be given the address or
find it by the MAC address, `00-A5-A6-BB-4C-72` on the self-test page.

- **Port 9100** takes the same bytes as USB. `DLE EOT 1` and the `GS I`
  identity requests answered in the same connection without the delay
  seen over USB. A 576-dot `GS v 0` raster job of 15,858 bytes was sent
  and the printer reported online afterwards.
- **A settings command over 9100** behaved as over USB. The printer
  sent no reply, stopped accepting connections 4.0 s after the command,
  and answered a status request at the same address 4.7 s after it. The
  first connection does not survive the restart: open a new one.
- **Port 80** serves "Ethernet WebConfig Version 2.02" (Zywell) over
  HTTP/0.9: `ip_info.htm` (address, mask, gateway, DHCP), `ip_config.htm`
  (DHCP or a fixed address), `prt_status.htm` (cover, cutter, paper,
  offline), `prt_test.htm` (send up to 512 characters, as text or hex;
  open the drawer; cut) and a Restart button. It asks for no password.
  It has no beeper or alarm settings.
- **Port 4000** is open and sends nothing on connect. The maker's
  PrinterTest tool builds socket addresses for 9100 and 4000
  (`0x40d63c`), so 4000 is likely the maker's own control port. Nothing
  was sent to it.
- A connect scan of all 65,535 TCP ports from a Mac on the same subnet,
  400 at a time with a 1 s timeout, took 164 s and found 4000 and 9100.
  It missed port 80, which answered when tried on its own: the web
  server drops connections under that load. Every other port, including
  515 (LPD) and 631 (IPP), was closed. UDP was not scanned.
- Anyone on the subnet can print, send settings commands over 9100, and
  change the address or restart the printer from the web page. None of
  it asks for a password.

## The commands were read from the maker's setting tool

The USB drive in the box holds `PrinterTestV5.2C_220526.2.exe`, a 32-bit
MFC program. It was not run. Its handlers build each command in a stack
buffer, fill the fields from the dialog's controls, and pass the buffer
unchanged to the port: the send routine at `0x425090` adds nothing. The
mapping from control to field came from the dialog resources (the
Advanced dialog, `140`, and P80 DIP Setting, `189`) and from the combo
box lists in the dialog init data.

| Command | Handler | Fields, in byte order |
|---|---|---|
| `cutterAlarm` | `0x408cd0` | on/off (`OFF`, `ON`), alarm counter, alarm time × 50 ms, alarm mode |
| `idleAlarm` | `0x408da0` | on/off, waiting time, alarm on, alarm off |
| `intelligentAlarm` | `0x408c40` | `LED × 2 + BEEP`, each 0 off and 1 on |
| `density` | `0x408f70` | level 1 to 8 |
| `dipSwitches` | `0x424940` | one byte: bit 0 cutter off, bit 1 beeper on, bit 2 58mm, bit 3 Chinese off, bit 4 42/56 characters, bit 5 virtual COM, bits 6 and 7 serial speed |

The serial speed bits are `00` for 19200, `01` for 9600, `10` for
115200 and `11` for 38400, from the order of the tool's combo box. The
self-test lists no serial port, so these bits were sent as `00` and have
no visible effect.

The DIP byte is written whole and cannot be read back, so changing one
switch needs the current value of the others. The factory value `0A` was
worked out from the self-test page: cutter on (bit 0 clear), beeper on
(bit 1 set), 72mm (bit 2 clear), Chinese off (bit 3 set), 48/64 characters
(bit 4 clear), USB printing (bit 5 clear).

The tool, the manuals and the drivers are not in this repository. They
came on the USB drive in the box; NETUM's support site is the place to
get them again.

## Not verified

- The beeper bit. `1F 1B 1F BF 08 00` was sent and the printer restarted
  as it does for every accepted setting. Nicholas, 2026-12-13: "I think
  master beeper worked." Page 1 of the self-test was not read back. If
  `Beeper enable` says `Yes`, or another page 1 line changed, the bit
  meanings above are wrong.
- What the intelligent alarm does. The tool groups it with the cutter and
  idle alarms under its kitchen function and offers `Group` and
  `Continue` for its mode; the self-test shows `Intelligent mode:
  Continuing`. No event that sounds it was tried.
- The units of the idle alarm's three numbers. The tool labels them in
  seconds; the self-test prints them without units.
- Bluetooth Low Energy. The self-test says `5.0 Dual Mode`, so the
  printer may offer a GATT service, which the iOS app would need. Its
  services were not read: the scan from the Mac could not run.
  `transports.bluetoothLowEnergy` is `null` until they are.
- Bluetooth Classic after a restart. The cutter alarm command arrived
  over SPP and took effect, but the Mac's SPP port has not answered since,
  across power cycles; macOS lists the printer as not connected. Whether
  the printer or the Mac drops the pairing is not known.
- Whether the address holds. DHCP gave the same address before and after
  one settings restart. A reserved address on the router would fix it.
- Printing from the apps. The apps raster at 384 dots, the CTP500's
  width; this printer has 576. A 384-dot sheet would print on the left
  two thirds of the paper. 576-dot `GS v 0` jobs were sent from a Mac over
  USB and port 9100; nobody checked the edges of the paper.
- The web page's forms. Only `GET` requests were sent; Save, Restart and
  the print test were not tried.
