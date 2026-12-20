# Receipt printers: the CTP500 first

The plan for printing received faxes on a receipt printer from the iOS and
Android apps. Written 2026-12-12 from Nicholas's ask in Discord #a-facsimile
("add support for printing to receipt printers, both the one I have, and the
one Dan has"). Tracked in [issue #14](https://github.com/arfct/facsimile/issues/14).
Hardware background is in [issue #1](https://github.com/arfct/facsimile/issues/1),
"Hardware plan".

Nicholas's printer is a Core Innovations CTP500 (Nicholas, 2026-12-12). Dan's
is a P1 mini thermal printer, `P1-85F9` (Dan's protocol notes, 2026-12-12).

## Decisions

From Nicholas, 2026-12-12:

1. **The CTP500 is the first printer.**
2. **Nicholas's unit is a recent one that speaks Bluetooth Low Energy.** It
   turned out to speak ESC/POS over the ISSC UART there, not the cat dialect
   over AE30 (see "Nicholas's unit" below). iOS and Android both reach it
   over Low Energy.

Made by the agent while writing this plan, open to change:

3. **The phone is the bridge.** A printer is attached to a phone machine. The
   machine still renders each fax to its 384-dot PNG and keeps it on the roll;
   when a printer is attached and reachable, the app also prints that PNG.
   This is path 1 in issue #1, and it keeps "the phone as fallback when the
   printer can't print" from issue #1's decisions.
4. **`printed` still means the machine has the fax.** The server learns
   nothing about printers. A fax that fails to print stays on the roll and is
   marked unprinted in the app; the app retries it when the printer next
   connects.
5. **Both CTP500 dialects are supported, and the app detects which one.**
6. **No new server code.** The machine's `width` stays 384.

## The CTP500

The name covers two different printers in the same shell
([joehahn.dev](https://joehahn.dev/article/cat-printer-ctp-500-clothing),
[CTP500-Print-Server](https://github.com/jamesccupps/CTP500-Print-Server)).
Both print 384 dots a row at 203 dpi on 58mm paper, with no cutter.

**Cat dialect** (most units; Bluetooth name often `Mini Printer-…`).
Framed packets: `51 78 <cmd> 00 <len lo> <len hi> <payload> <crc8> FF`, CRC-8
over the payload only.

- `A4 [30+n]` darkness 1 to 5; `AF [lo hi]` energy; `BE [0]` image mode;
  `BD [n]` motor speed, sent again every 200 rows.
- `A2 [48 bytes]` one row, LSB is the leftmost dot, 1 is black; `BF [runs]` one
  row run-length coded as `(colour << 7) | count`, used when shorter than `A2`.
- `A1 [lo hi]` feed in dots; some firmware ignores it, so feed blank rows.
- `A3 [00]` state request, answered by `51 78 A3 01 …`; `AE [10]`/`AE [00]`
  from the printer pause and resume sending.
- Transport: Bluetooth Low Energy service `AE30` (some units `AF30`), write
  `AE01` without response, notify `AE02`. MTU 247 measured on one unit. Some
  units also answer on RFCOMM.
- Job layout: CTP500-Print-Server's `catproto.build_job`, energy 14000, speed 20.

**ESC/POS dialect** (InstaPrint/CorePrint units). Bluetooth Classic RFCOMM,
channel 1.

- `1B 40` reset; `1D 49 F0 nn` darkness; `1D 76 30 00 xL xH yL yH` raster,
  48 bytes a row, MSB is the leftmost dot; `0A` feed a line; `1E 47 03` status.
- Job layout: CTP500-Print-Server's `protocol.build_job`, in blocks small
  enough for the printer's buffer as that file sets them.

**Nicholas's unit** (verified on Nicholas's Android phone, 2026-12-12).

- Advertises as `Stone Printer`. Over Low Energy it offers no `AE30` or
  `AF30` service, only the ISSC (Microchip) transparent UART: service
  `49535343-fe7d-4ae5-8fa9-9fafd205e455`, write
  `49535343-8841-43f4-a8d4-ecbe34729bb3` (write, write without response),
  notify `49535343-1e4d-4bd9-ba61-23c647249616` (read, notify). MTU 512 on
  Android.
- It did not answer the cat `A3` state request in 1.5 s or 2.5 s, so the
  Android app took it for ESC/POS and sent the ESC/POS job over the UART. The
  test sheet printed correctly (Nicholas: "That worked").
- So the UART carries either dialect, and the apps detect the dialect there
  the same way as on RFCOMM. Over `AE01`/`AE02` the dialect is always cat.
- ESC/POS has no end-of-job reply: a job counts as printed once every byte is
  written.
- The scan cannot rely on the advertised service: the apps list every named
  device, with the ones advertising `AE30`, `AF30` or the ISSC service, or
  with a printer's name (`printer`, `ctp`, `coreprint`, `core print`, `yhk`, `aiprint`,
  or `P1-` first), at the top.

**Detection:** send the cat state request (`A3`) twice, 1.5 s then 2.5 s; an
`A3` reply means cat, anything else means ESC/POS. This is
CTP500-Print-Server's `_detect`.

**Encoders are ported from CTP500-Print-Server**, which is MIT licensed
(copyright 2026 James Cupps). Each ported file names it and carries its notice.
The ports are checked byte for byte: `tools/printer-fixtures.py` runs the
Python reference on fixture PNGs and writes the expected bytes, which the
Swift and Kotlin unit tests compare against.

## The Phomemo M02 and the NETUM NT-861

Added 2026-12-13 in [2026-12-13-phomemo-netum.md](2026-12-13-phomemo-netum.md):
both speak ESC/POS raster, the M02 with Phomemo's header and footer over
`FF00`/`FF02`, the NT-861 at 576 dots with a cut.

## The P1

From Dan's protocol notes, posted in the Discord thread on 2026-12-12 and
read from the `iPrint` app (`com.frogtosea.iprint`, `PrintModelUtils.p1`) and
his unit (firmware `3.0.49`).

The P1 speaks the cat dialect, so the same encoder and transport serve it.
Only its profile differs:

- Advertises as `P1-…` with service `AF30`; the primary service is `AE30`,
  with the same `AE01` write and `AE02` notify. Also SPP on RFCOMM channel 1
  with the same `51 78` packets.
- 384 dots a row at 200 dpi on 58mm paper.
- Energy `5000`, speed `10`, no `A4` darkness packet.
- `BF` only when the run-length row is under 48 bytes, otherwise `A2`.
  The CTP500 reference uses `BF` up to 48.
- Writes in chunks of at most 180 bytes and at most MTU − 3, 4 ms apart.
- `A1` feeds paper on the P1, so the job ends with `A1 [96]` rather than
  blank rows.
- Job order: `A8`, `AF`, `BE 00`, `BD 0A`, the rows, `A1`, then `A8` and `A3`
  to confirm.

**Profile choice.** The app picks the profile by advertised name: `P1-` is
the P1, anything else is the CTP500 profile. The fixture tool writes a
`.p1` job for each fixture from these notes, and the CRC-8 vectors in Dan's
notes match the encoder's CRC.

## Platforms

- **iOS:** Core Bluetooth only, so Low Energy only: the cat dialect over
  `AE01`/`AE02`, and either dialect over the ISSC UART. An ESC/POS unit
  reachable only over RFCOMM needs MFi on iOS, which it doesn't have; the
  Printer page says it did not answer.
- **Android:** the cat dialect over `AE01`/`AE02`, either dialect over the
  ISSC UART, and either dialect over RFCOMM.
- Both apps remember the dialect with the printer and show CONNECTION (LOW
  ENERGY or CLASSIC) and KIND (CAT or ESC/POS) on the Printer page.

## In the apps

- **Printer setting.** Setup gains a Printer row: scan, pick, connect, detect
  the dialect, print a test sheet, forget. One printer per phone.
- **On receive.** After a fax is rendered and saved, the app prints its PNG if
  a printer is attached and reachable. While printing, the roll's printing
  animation runs as it does now.
- **Unprinted faxes.** A fax that didn't print is marked on the roll. The app
  prints unprinted faxes, oldest first, when the printer connects. A long press
  on a fax offers Print, which also reprints.
- **Feed.** After each fax the printer feeds enough to clear the tear bar; the
  CTP500 has no cutter.
- **Darkness:** the reference's "normal" preset. No setting in the first build.

## Not in this build

- Waking the iOS app in the background when the printer turns on
  (`bluetooth-central`, a pending connect). Issue #1 describes it; it comes
  after printing works in the foreground.
- Printing from Android's background poll without the app open, beyond what
  `PollWorker` already runs.

## Not verified

- The P1 profile is built from Dan's notes, not from a print by this app.

- No cat-dialect CTP500 has been connected. Magritte is not in Bluetooth
  range of either printer. Nicholas's unit printed in ESC/POS over the
  ISSC UART (above), from Android and from iOS (Nicholas's iPhone,
  2026-12-12: "It printed.").
- The GATT service varies between units (`AE30`, `AF30`, or only the ISSC
  UART on Nicholas's); the apps take any of them. Other variants may exist.
- Print speed over Low Energy: one unit moved a full page in under 2 s at MTU
  247. Not measured here.
- iOS: the Core Bluetooth service has only run in the Simulator, which has no
  Bluetooth (the Printer page says so). Scan, connect, the A3 check, write
  pacing (about 5.6 KB/s plus AE pause/resume) and the end-of-job state reply
  are untested on a printer. The encoders match the fixtures byte for byte.
- iOS over the ISSC UART printed on Nicholas's unit (2026-12-12). Not
  measured: the write length iOS allowed, and whether long jobs arrive whole
  at about 5.6 KB/s with no flow control and no reply to confirm the print.
- A CTP500 reachable only over RFCOMM (no Low Energy at all) cannot be used
  from iOS.
