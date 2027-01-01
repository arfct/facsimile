# Fast printing and more than one printer

Nicholas printed to a NETUM NT-861 (it advertises `TM-m30III`) from Android
over Low Energy and it printed in stutters, as the CTP500 did. His ask: "also
allow multiple printers to be added. I want the fast printing, even if it
buffers and then prints all in one shot."

Follows docs/plans/2026-12-12-receipt-printers.md,
docs/plans/2026-12-12-background-printing.md and
docs/plans/2026-12-13-phomemo-netum.md.

## What his log shows

On his Android phone (Verdigris) the NT-861 serves:

| Service | Characteristic | Properties |
|---|---|---|
| `49535343-fe7d-…-9fafd205e455` (ISSC UART) | `1e4d` notify (16), `8841` write + write without response (12) |
| `18f0` | `2af0` notify, `2af1` write + write without response (12) |
| `e7810a71-…` | `bef8d6c9-…` (30) |

MTU 185, connection interval 12 (15 ms). The app picked `2af1`, ESC/POS, and
wrote with response (`WRITE_TYPE_DEFAULT`) with 8 ms after each chunk.

## The rate math

- The NT-861 prints up to 250 mm/s. 576 dots a row is 72 bytes; 8 rows a mm.
  Keeping up: 250 × 8 × 72 = **144,000 bytes/s, about 141 KiB/s**.
- What it got: one acknowledged write of at most 182 bytes (MTU 185 − 3)
  per one or two connection events of 15 ms, plus 8 ms of our own after
  each: **roughly 5–8 KB/s**, which feeds about 9–14 mm/s. The printer
  prints what it has, runs dry, stops, starts: the stutter.
- The CTP500 path over RFCOMM: 180-byte chunks 10 ms apart, 18 KB/s at
  best, 48 bytes a row: about 15 mm/s after write time. Slow, but the CTP500
  prints slowly anyway; left as is.
- The best Low Energy can do here: high connection priority (7.5–15 ms
  interval), write without response, several 182-byte packets per event.
  Optimistically 50–100 KB/s; on most phones 20–60 KB/s. **Still below
  144 KB/s**, so streaming alone cannot keep the NT-861's motor running.
  Hence storing bands before printing them.

## 1. Throughput

A pure choice of write path per printer (`WritePacing` on Android,
`PrinterPacing` on iOS), unit tested:

| Printer | Link | Path |
|---|---|---|
| P1 | any | unchanged: 180-byte chunks, 4 ms apart, cat flow control |
| CTP500 (and unknown names) | cat AE01 or ISSC UART | unchanged: MTU-sized, 8 ms apart (Android), 5,600 bytes/s (iOS), cat flow control |
| CTP500 (and unknown names) | an ESC/POS-only service | unchanged: acknowledged, 8 ms apart (Android); acknowledged, 3 in flight (iOS) |
| M02, M02S, M02 PRO, NT-861 | Low Energy, write without response allowed | **fast**: write without response, MTU-sized, no pause of our own, gated by the stack |
| M02, M02S, M02 PRO, NT-861 | Low Energy, write with response only | **acknowledged**, no pause of our own |
| M02 family, NT-861 | RFCOMM (Android) | **fast**: 1 KB writes, no pause; RFCOMM's credits pace it (phomemo-tools writes the whole job to `/dev/rfcomm0` the same way) |
| CTP500, unknown | RFCOMM (Android) | unchanged: 180 bytes, 10 ms apart |

Android, fast: `requestConnectionPriority(HIGH)` after connecting (every Low
Energy link; it changes only the interval). Each buffer is handed to
`writeCharacteristic` with `WRITE_TYPE_NO_RESPONSE`; the next waits for
`onCharacteristicWrite`, which for writes without response comes when the
stack has room again (all versions). A refused start (Android 13+
`ERROR_GATT_WRITE_REQUEST_BUSY`, or `false` before) is retried 2 ms later.

iOS, fast: `writeValue(_:for:type: .withoutResponse)` while
`canSendWriteWithoutResponse`, in `maximumWriteValueLength(for:
.withoutResponse)` pieces; when it is false, wait for
`peripheralIsReady(toSendWriteWithoutResponse:)`. No sleep of our own.

Flow control kept: the cat dialect's pause/resume as before. For the NT-861,
XOFF (`13`) and XON (`11`) on its notify characteristic hold sending off, as a
serial receipt printer signals a full receive buffer. Not for the Phomemos:
their status replies are binary and could hold a `13`.

## 2. Buffer, then print: stored bands

For the NT-861 (Epson TM-m30III command set) each band of rows is stored in
the print buffer whole, then printed with one command, so the motor runs at
full speed through the band whatever the link's rate:

    1D 28 4C pL pH 30 70 30 01 01 31 xL xH yL yH d…   GS ( L fn 112: store raster
        p = 10 + k, k = (x + 7) / 8 × y; a = 48 (mono), bx = by = 1, c = 49 (colour 1)
    1D 28 4C 02 00 30 32                               GS ( L fn 50: print it

The job: `1B 40`, then store + print for each band, then the same feed and
half cut as before (`1B 64 03 1D 56 42 00`).

**Band size**: `STORED_BAND_BYTES = 65,520` (a constant, `RasterJobs` on
both platforms), the most one `GS ( L` carries: p is 16 bits and 10 of it are
parameters. Rows per band = the largest multiple of 8 rows whose data fits:
576 dots → **904 rows (113 mm), 65,088 bytes**; 512 → 1,016; 384 → 1,360.

It was 16,384 (224 rows, 28 mm) until 2026-12-14. Over Bluetooth the NT-861
stopped between those bands, a couple of times a fax (Nicholas: "it still
appears to lurch a couple times. can we have it buffer all before
printing?"). The paper stops while the next band arrives, so fewer, larger
bands mean fewer stops: a typical fax (2,250 rows at 576 dots, 162 KB) went
from 11 bands to 3.

A whole fax in one band needs `GS 8 L` (a 32-bit p) and a print buffer that
holds 162 KB. Epson documents `GS 8 L` for the TM-m30III.

**Answered 2026-12-20: `GS 8 L` whole-fax blocks are Epson-only.**

- **NT-861** over Ethernet (10.0.5.35, answers `ZYWELL` / `P80-Serials`):
  `GS 8 L` with 128 rows printed correctly; `GS 8 L` with 2,048 rows
  (147,451 bytes) printed a ton of garbage. After a power cycle the app's own
  encoding, `GS ( L` fn 112 bands of 904 rows (904 + 904 + 240 for a
  2,048-row image, 147,568 bytes), printed clean in three runs. The NT-861
  takes data at a steady ~16.8 KB/s over Ethernet whatever the command. It
  keeps 904-row `GS ( L` bands; nothing sends it `GS 8 L` (a test on each
  platform checks its job has no `1D 38 4C`), nor the generic ESC/POS 80MM.
- **TM-m30III** over Wi-Fi (3–10 KB/s, stalls of seconds): one `GS 8 L`
  block of 2,048 rows then `GS ( L` fn 50 printed well in one run; it now
  gets whole-fax `GS 8 L` blocks (`EPSON_STORED_ROWS`,
  `docs/plans/2026-12-18-epson-tm-m30iii.md`).

**Buffer test** (debug builds, iOS: BUFFER TEST on a receipt printer's page,
`BufferTest.swift`).

A first version stored whole faxes with `GS 8 L` fn 112 (32-bit p). On
2026-12-14 one block of 2,250 rows (162,000 bytes) printed in 4 to 5 bursts
over Bluetooth (Nicholas): the NT-861 does not hold a fax that size, and
each burst was about a quarter to a fifth of it, near 32 to 40 KB.

To find the size with less paper, each test now sends a pair of `GS ( L`
bands of one size (16, 24, 32 or 48 KB; at 576 dots 224, 336, 448 or 680
rows a band), each printed after it is stored. Two bursts and END: the
printer holds a band that size. `STORED_BAND_BYTES` becomes the largest
size that passes. Nicholas asked for larger bands too: 64, 96, 128 and
162 KB, one band each (`GS ( L` for 64 KB, `GS 8 L` above), and the 64 KB
band again, 40% black like text, to tell dark rows from the buffer.

On 2026-12-14 the plain and dark 64 KB bands both printed fast, and Nicholas
found the larger sizes good: dark rows are not the cause, and the 64 KB
bands (`STORED_BAND_BYTES` 65,520, the most one `GS ( L` carries) stay.

**Getting every fax printed.** A fax that fails is tried again 5 s and then
15 s later while it is still queued and its printer on (iOS
`Machine.printRetries`, Android `PRINT_RETRY_MS`); after that it waits for the
printer's next connect, as before. A job cut short part way through a stored
band leaves the printer waiting for the rest of it, so it would read the next
job as image data. The next job on that printer starts with 65,535 zero bytes
(`finishCutShort`, `FINISH_CUT_SHORT`): they fill out the band with white
rows, never printed, and the job's `ESC @` clears it. Not tried on the
printer: that the NT-861 ignores NUL outside a command, and what a band cut
short does.

The M02 family keeps GS v 0 (Phomemo's firmware knows no GS ( L), and so do
the CTP500 and P1. Each printer has a **STORE THEN PRINT** switch (on for the
NT-861) to fall back to GS v 0 if the NT-861 does not take GS ( L.

**Speed and density (GS ( K)** is left out: Epson's `GS ( K 02 00 32 m`
(speed) and `GS ( K 02 00 31 m` (density) are documented for genuine TM
printers, but what the clone does with them is unknown, and the motor speed
is not the bottleneck. Worth trying once the bands work.

## 3. Instrumentation

One info line per job, under the printer log tag (`Tag.PRINTER` on Android,
the `printer` category on iOS):

    Job NT-861: 162345 bytes, 2250 rows, stored-bands, fast writes, 4.02 s, 40.4 KB/s

`stored-bands`, `legacy` (GS v 0, the cat dialect) for the encoding, and
`fast writes`, `acknowledged writes` or `paced writes` for the path. KB is
1,000 bytes.

## 4. More than one printer

- The PRINTER screen lists every printer added: name, model, kind, status,
  an ON/OFF switch, and per printer PRINT TEST SHEET and REMOVE. ADD A
  PRINTER searches, as before.
- Each received fax is queued for every printer that is on. Each printer has
  its own queue, its own link and its own lock; one that fails or is out of
  range leaves the others printing. A fax shows NOT PRINTED while any
  printer that is on still waits to print it.
- Turning a printer off or removing it drops its queue.
- Migration: the one saved printer becomes the first in the list (on);
  faxes marked unprinted are queued for it.
- Android storage: `printers` preferences, key `list` (JSON array) and
  `queues` (JSON object, address → fax IDs). The old single-printer keys are
  read once and cleared. `SavedFax.unprinted` stays, as "waits for some
  printer", for the roll and the widget.
- iOS storage: `printers` in UserDefaults (JSON array of `PrinterChoice`,
  with `enabled`); the old `printer` key is read once and removed.
  `print-queues.json` (printer UUID → fax IDs) replaces `unprinted.json`,
  whose IDs are queued for the migrated printer.
- Background printing per printer. Android: each printer is its own
  companion association, observed; the presence of any of them starts the
  print service, which prints the queues of every printer that has one
  (in parallel, each with its own timeout); a poll in the worker does the
  same. iOS: one central, a standing connect per printer that is on; state
  restoration takes back every one of them; each printer's connect prints
  its queue.

## 5. Not verified (needs his hardware)

- That the NT-861 takes `GS ( L` fn 112 / fn 50 at all, and a 16 KB band.
  If it prints nothing or garbage: switch STORE THEN PRINT off.
- The real rate of write without response on his phone and on an iPhone;
  the job log line gives it.
- That the NT-861's Low Energy module does not drop writes without response
  when its buffer fills (the reason 7a56769 moved to acknowledged writes). If
  a fast job prints garbled or stops half way, that is it: the fix is
  acknowledged writes with the stored bands, which still print each band in
  one go.
- That it sends XON/XOFF at all.
- Phomemo M02 over fast writes (no M02 here to try).
- Two printers printing at once from one phone: the Bluetooth stack shares
  the radio; each gets roughly half the rate.
- ROTATE on a real M02: that bottom first is what he wants. It is one switch
  per printer to undo.

**Bytes do go missing (2026-12-24).** From a Pixel over Bluetooth, two faxes
came out with `(L02` printed at the right, the page cut off at the left, and
images missing. `(L02` is the print command `1D 28 4C 02 00 30 32` without its
`1D`: the stored band came up a byte short and took it. That band never
printed, and the next one printed 4 characters (48 dots) over.

- The NT-861 now gets acknowledged writes on Low Energy where the
  characteristic allows them, on both phones. This replaces **fast** for it in
  the table in section 1. The Phomemos stay fast.
- 512 NULs (`BAND_GUARD`, `bandGuard`) follow each `GS ( L` band, so a loss of
  up to 512 bytes no longer reaches the print command. The band then prints,
  shifted from the loss on.

Not tried on the printer yet, and neither is the acknowledged rate.

## 6. Machines (FAX NUMBER)

Nicholas: "Phomemo should probably print bottom first. lets add an option for
rotate. Lets have the list of printers show up in the machine settings. Lets
call those settings Fax Number, then use machines to list the printer.
Include On Screen as the first machine. You can also pick a default, or tap
on a machine to see its settings. Add Add Machine to the bottom."

**Screens.** The setup sheet (name, number, code) is now titled FAX NUMBER, on
both phones; the roll's button that opens it is labelled FAX NUMBER for
accessibility. Under the number, once claimed, a MACHINES section lists:

1. ON SCREEN, this phone's roll. Always first, cannot be removed.
2. Each printer by name, with its model and state in brief (`M02 PRO, READY`,
   `TM-M30III, OFF`, `..., 2 WAITING`).
3. ADD MACHINE, which runs the old printer search and add (on Android, with
   the companion association that turns background printing on).

The default is marked DEFAULT. Tapping a machine opens its page:

- ON SCREEN: DEFAULT.
- A printer: DEFAULT, PRINTS FAXES, MODEL, CONNECTION, KIND, STATUS, IN THE
  BACKGROUND (Android), ROTATE, STORE THEN PRINT where the model takes it,
  CONNECT (Android), PRINT TEST SHEET, REMOVE.

DEFAULT is a switch, on for one machine at a time (2026-12-27; it was YES/NO
with a MAKE DEFAULT button). Turning it on takes the default from the machine
that had it. Turning it off on a printer gives it to ON SCREEN, and the
printer still prints faxes until PRINTS FAXES is off too. ON SCREEN's can't
be turned off while it is the default.

The separate PRINTER page and its row are gone. Debug hooks: `show=machine`
/ `FACSIMILE_SHOW=machine` opens the first printer's page (`printer` still
works), `show=add_machine` / `FACSIMILE_SHOW=add-machine` opens ADD MACHINE;
the fake printers are an M02 Pro (the default), a TM-m30III, and a Stone
Printer that is off.

**Default (Nicholas's call).** Exactly one default machine: ON SCREEN or one
printer.

- The default gets every fax. A printer that is the default always prints;
  its PRINTS FAXES switch is on and can't be turned off. Making a printer the default turns it on.
- ON SCREEN as the default means faxes are only shown, not printed by it.
- Every other printer prints every fax only if its own PRINTS FAXES switch is
  on.
- The roll shows every fax regardless.
- Receivers of a fax = the default printer plus every printer that is on
  (`PrinterBook.receivers`), each with its own queue as before.
- Stored as `defaultMachine`: `on-screen` or the printer's ID (iOS
  UserDefaults, a UUID) / address (Android SharedPreferences). A new install
  stores `on-screen`. Nothing stored with printers set up (an install from
  before machines, including one migrated from the single printer) makes the
  first printer that is on the default, or ON SCREEN with none on. A stored
  printer that is no longer in the list, or that is removed, falls back to
  ON SCREEN.

**ROTATE.** Per printer, prints the fax turned 180° so its bottom comes out
first. On by default for the Phomemo M02 family (M02, M02S, M02 Pro) and,
since 2026-12-14, the NT-861 (Nicholas: "print is upside down by default");
off for the rest. A printer stored before ROTATE gets its model's default, and
so does one stored before CUT (no `cut` key): that turns ROTATE on for an
NT-861 saved with it off, once. It applies
to faxes and the test sheet. The 1-bit image is turned after scaling to the
printer's width and before encoding (`RasterJobs.rotate180`: last row first,
each row right to left; padding bits past the printer's dots stay white), so
with STORE THEN PRINT the whole image is turned, then cut into bands. Tests:
byte-exact turns with and without padding, twice is the same, a turned job
equals the job of the turned image for every profile with and without bands.

**MORE SETTINGS.** A section on a printer's page, under ROTATE, for the
switches only some models have:

- **CUT** (receipt printers: NT-861 and ESC/POS 80MM; on by default). On, the
  job ends as before: `1B 64 03 1D 56 42 00` (feed 3 lines, feed to the
  cutter, half cut). Off: `1B 64 07`, 7 lines fed and no cut.
- **BEEP** (receipt printers; off by default). On adds `1B 42 02 02` after
  the footer: `ESC B n t`, the buzzer command of Chinese ESC/POS firmware
  (n beeps, t × 50 to 100 ms each by maker). It is not Epson's, and Epson's
  settings commands did nothing on the NT-861 (devices/netum-nt-861). The
  printer's beeper DIP switch was set off on 2026-12-13 and may silence it.
- **STORE THEN PRINT** (NT-861) moves here from beside ROTATE.

Stored per printer as `cut` and `beep`, kept when the same printer is added
again. Other models ignore both.

## Addendum: everything is added from ADD MACHINE (2026-12-24)

Asked for by Nicholas in Discord #a-facsimile.

- ADD MACHINE starts with ADD CROSSPOINT E-READER and ADD BY SERVER, above the
  printer search. FAX NUMBER no longer has a row for either.
- A paired e-reader is listed under FAX MACHINES after the printers by server.
  Its page removes it or pairs another. While one is paired, ADD MACHINE does
  not offer ADD CROSSPOINT E-READER, because a machine has one reader.
- Leaving either page after connecting goes to the list, and otherwise back to
  ADD MACHINE.
- The notes under NUMBERS and FAX MACHINES are gone. RECEIPTS is now READ
  RECEIPTS.

## Addendum: GET A PRINTER (2026-12-31)

Asked for by Nicholas in Discord #a-facsimile.

- ADD MACHINE's NEARBY ends with GET A PRINTER, under the search. It opens
  `https://facsimile.fyi/machines` over the app: in a Safari view on iOS, in a
  Custom Tab on Android.
- The page (`site/machines.html`) is the home page's printers table with no
  header, footer or other sections. The table is in both files, and
  `server/test/site.test.ts` fails if they differ.
