# Receipt printers: the Phomemo M02 and the NETUM NT-861

Nicholas, 2026-12-13: "I got Phomemo Mini Sticker Printer, M02, and NETUM
NT-861". This adds both to the printers in
[2026-12-12-receipt-printers.md](2026-12-12-receipt-printers.md). Neither has
been connected to the app yet: everything below comes from public sources,
cited inline, and the byte layouts are checked only by the encoder tests.

## The Phomemo M02

The "Mini Sticker Printer" sold as the M02. Sources:

- vivier/phomemo-tools, README section 4 "Protocol for M02" and
  `tools/phomemo-filter.py`:
  <https://github.com/vivier/phomemo-tools>,
  <https://github.com/vivier/phomemo-tools/blob/master/tools/phomemo-filter.py>
- sgrankin/phomemo, `PROTOCOL.md` ("Phomemo M02-family BLE protocol"):
  <https://github.com/sgrankin/phomemo/blob/main/PROTOCOL.md>
- ryo-endo/phomemo-printer (BLE, `FF02` write, `1F 11 02 04`):
  <https://github.com/ryo-endo/phomemo-printer>

What they agree on:

- **Transport.** Low Energy, vendor service `FF00`: write `FF02`, notify
  `FF01`, and `FF03` of unknown use. vivier also prints over Classic RFCOMM
  channel 1 (`rfcomm connect … channel 1`), so Android may see it either way.
- **Advertised name.** The model: `M02`, `M02S`, `M02 Pro`, `M02X`, `T02`
  (sgrankin). vivier's unit shows as `Mr.in_M02` over Classic.
- **Width.** 384 dots a row, 48 bytes, at 203 dpi (8 dots/mm), on 53 mm
  paper (48 mm printed). Others differ: M02S 512 dots (64 bytes), M02 Pro 576
  dots (72 bytes) on 80 mm (sgrankin's table). The app takes the width from the
  name: `M02S` 512, `M02 PRO` 576, other `M02`/`T02` 384.
- **Job bytes** (vivier, section 4):

      1B 40                       ESC @, reset
      1B 61 01                    ESC a 1, centre
      1F 11 02 04                 Phomemo init
      1D 76 30 00 wL wH nL 00 ..  GS v 0, w bytes a row, n ≤ 255 lines a block
      1B 64 02                    ESC d 2, print and feed 2 lines
      1B 64 02                    ESC d 2
      1F 11 08                    footer: status queries
      1F 11 0E
      1F 11 07
      1F 11 09

  Raster rows are MSB the leftmost dot, 1 black, as the app already packs.
  Blocks of at most 255 lines: the firmware caps the line count at `0xFF`
  (both sources).
- **Pacing.** sgrankin: M02 family takes Write Request (acknowledged writes);
  chunks of at most MTU − 3; about 2 ms between unacknowledged writes. The
  iOS app sends acknowledged writes when `FF02` allows them (the module sets
  the pace, as it does for the CTP500's ESC/POS), otherwise unacknowledged at
  the CTP500's 5.6 KB/s. Android writes 180-byte chunks, 10 ms apart, the
  CTP500's ESC/POS pacing.
- **Replies.** The footer's queries get `1A …` notifications on `FF01`
  (battery, firmware, serial). The app does not wait for them: as with the
  CTP500's ESC/POS, the job counts as printed once every byte is written.

**The M02X is different** (sgrankin): `1F 11 02 02` not `02 04`, no 255-line
cap, unacknowledged writes 30–60 ms apart, and it must stay connected until it
notifies `1A 0F 0C`. Nicholas's unit is an M02, so the M02X gets no profile of
its own; by name it falls to the M02 profile, which is unverified for it.

## The NETUM NT-861

Sold as "NETUM NT-861" / "NT-H861", an 80 mm desktop receipt printer with an
auto-cutter. Sources:

- NETUM's product page:
  <https://www.netum.net/pt/products/nt-861-desktop-80mm-thermal-receipt-printer>
  (203 dpi, print width 72 mm default / 80 mm max, paper 58 or 80 mm, USB + LAN
  + Bluetooth, "ESC/POS emulation", SDKs for Android and iOS, auto-cutter
  half cut).
- NETUM's Amazon FAQ PDF for the NT-H861:
  <https://m.media-amazon.com/images/I/515LnbAPVTL.pdf> (default Bluetooth name
  `TM-m30III`, pairing PIN `0000`; a self-test page shows the current
  Bluetooth name).
- Generic BLE ESC/POS services seen on this class of printer:
  `18F0`/`2AF1` (WebBluetoothCG's printer demo,
  <https://github.com/WebBluetoothCG/demos/blob/master/bluetooth-printer/index.html>),
  `E7810A71-…`/`BEF8D6C9-…` and the ISSC UART
  (<https://github.com/Ricka7x/expo-thermal-printer>,
  <https://github.com/bitbank2/Thermal_Printer/blob/master/src/Thermal_Printer.cpp>).
  No source names the NT-861's own GATT layout.

What is established: ESC/POS, 203 dpi, 72 mm printed on 80 mm paper, which is
**576 dots a row (72 bytes)**, and a cutter.

What is not: **whether its Bluetooth is Classic only or also Low Energy.**
No source says. Desktop ESC/POS printers sold with Square and other POS apps
are usually Classic SPP (with MFi for iPhone), and the default name
`TM-m30III` copies an Epson model that pairs with iPhones over MFi. So:

- **Android** reaches it over Classic RFCOMM (the SPP service, or channel 1),
  as it does the CTP500, and over Low Energy too if it serves one of the
  generic ESC/POS services above.
- **iOS** reaches it only if it serves one of those services over Low
  Energy. A Classic-only unit is MFi territory, which this app does not use;
  it simply does not appear in the iPhone's list. If Nicholas's unit is
  Classic-only, the NT-861 is Android-only.

- **Advertised name.** By NETUM's FAQ, `TM-m30III` by default; the app also
  takes `NT-861`, `NT-H861` and `NETUM` in the name.
- **Job bytes** (generic ESC/POS, unverified on this printer):

      1B 40                       ESC @, reset
      1D 76 30 00 48 00 nL nH ..  GS v 0, 72 bytes a row, n ≤ 255 lines a block
      1B 64 03                    ESC d 3, print and feed 3 lines
      1D 56 42 00                 GS V 66 0, feed to the cutter and half cut

  No darkness command: the CTP500's `1D 49 F0 nn` is not standard ESC/POS
  (standard `GS I` asks for printer ID). Blocks of 255 lines, the conservative
  cap; the CTP500 took 256.
- **Pacing.** As the CTP500's ESC/POS: Android 180-byte chunks 10 ms apart
  over RFCOMM; acknowledged writes over Low Energy where allowed, on both
  apps.

## Width

Faxes are 384 dots wide. For a wider printer (NT-861 576, M02 Pro 576, M02S
512) the rows are scaled to the printer's width, keeping aspect, so a fax
fills the paper: each output dot takes the source dot at
`floor(x × 384 / width)`, each output row the source row at
`floor(y × 384 / width)`; the height is `round(height × width / 384)`. Nearest
neighbour, so the dither keeps hard black and white dots. For a narrower
printer the same rule scales down. The test sheet goes through the same path.

## Profile choice

By advertised name, then by service:

| Name contains (case-insensitive) | Profile | Dots | Job |
| --- | --- | --- | --- |
| starts `P1-` | P1 | 384 | cat (P1) |
| `M02S` | M02S | 512 | Phomemo |
| `M02 PRO`, `M02PRO` | M02 PRO | 576 | Phomemo |
| `M02`, `T02` | M02 | 384 | Phomemo |
| `NT-861`, `NT-H861`, `NETUM`, `TM-M30` | NT-861 | 576 | ESC/POS with cut |
| anything else | CTP500 | 384 | cat, or the CTP500's ESC/POS |

The Phomemo and NT-861 profiles are ESC/POS only: the apps do not ask them in
the cat dialect, which they would not understand. Over Low Energy a link on
`FF00`, `18F0` or `E7810A71-…` is ESC/POS without asking. A printer with one
of those names, or advertising one of those services, is listed near the top
of the scan, as the CTP500 and the P1 are.

## Not verified

- No M02 or NT-861 has been connected. The job bytes follow the sources and
  are checked by byte-exact encoder tests only.
- The NT-861's Bluetooth: Classic only, or also Low Energy, and its
  advertised name on Nicholas's unit. If Classic only, the iPhone cannot reach
  it and it is not listed there.
- The NT-861 GATT layout if it has one (`18F0`, `E7810A71-…`, ISSC or `FF00`
  are all taken).
- Whether the NT-861 prints 576 dots in its default 72 mm setting (the
  self-test page shows it).
- The M02's write types and the pacing it needs from a phone; whether it
  wants the four footer queries; how far `ESC d 2` twice feeds past the tear
  edge.
- M02S, M02 Pro, M02X and T02 profiles come from sgrankin's table, not from
  any unit here.

## For Nicholas to check

On each phone, for each printer:

1. Turn the printer on. For the NT-861, hold FEED while powering on to print
   its self-test page and note the Bluetooth name and whether it lists BLE.
2. Android: pair the NT-861 in Android's Bluetooth settings first (PIN
   `0000`) if it is Classic only.
3. In Facsimile: SETUP > PRINTER > SEARCH > pick the printer (`M02…`, or the
   NT-861's name) > check MODEL shows M02 (or NT-861) and KIND shows ESC/POS > PRINT TEST
   SHEET.
4. Check the sheet: full width (48 mm on the M02, 72 mm on the NT-861), not
   cut off or shifted, no missing bands; on the NT-861 the paper is cut after.
5. Send a fax to the machine and check it prints on receipt.
6. If nothing prints, send the printer's name, which phone, and the
   MODEL and KIND shown.

## Names shown

A printer shows as its maker and model when its advertised name matches one,
by the same rules as the profile (2026-12-14, Nicholas): `TM-m30III`,
`NT-861`, `NT-H861` or `NETUM` show as NETUM NT-861; `M02`, `M02S`,
`M02 Pro`, `M02X` and `T02` as PHOMEMO and the model. Other names (`P1-…`,
`Stone Printer`, ESC/POS PRINTER) show as they are. The advertised name is
still what is saved, because the profile is matched from it. In the list of
printers found, a matched printer shows the model name with the advertised
name under it (`CatProtocol.Profile.modelName(advertised:)` on iOS,
`PrinterProfile.modelName` on Android).
