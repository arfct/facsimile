# Epson TM-m30III

Nicholas (2026-12-18, Discord #a-facsimile): "Can you add support for the
Epson TM-m30III Series thermal printer".

Before this plan, a real TM-m30III was already reachable in one way and
misnamed in another:

- On the network it prints today as **ESC/POS 80MM**
  (`docs/plans/2026-12-13-network-printers.md`): it answers on TCP 9100,
  and anything there that is not a ZYWELL is the generic profile.
- Over Bluetooth, every name containing `TM-M30` is taken as the NETUM
  NT-861, because the NT-861 advertises `TM-m30III`
  (`docs/plans/2026-12-13-phomemo-netum.md`). A real Epson would get the
  NT-861's settings: its beep (`ESC B`, not an Epson command), XON/XOFF, and
  the NETUM name on the machine page.

This plan gives the Epson its own profile and tells the two apart.

## What the printer is

From Epson's TM-m30III Technical Reference Guide (M00146604, rev. E and F)
and the ESC/POS command reference's TM-m30III list:

- 80 mm paper, 203 dpi, 72 mm printed: **576 dots a row**, an autocutter.
  58 mm paper is a setting; this plan covers 80 mm only, as the generic
  profile does.
- Two models. **Standard**: USB-B, USB-C (USB-PD), USB-A, Ethernet.
  **Wi-Fi + Bluetooth**: the same, plus Wi-Fi and Bluetooth 5.0 dual mode.
- **Bluetooth names**: Classic `TM-m30III_xxxxxx`, Low Energy
  `TM-m30III_xxxxxx-L`, where `xxxxxx` is the last six digits of the serial.
  The NT-861's name is `TM-m30III` with nothing after it.
- **Bluetooth LE** needs "the development kit (Epson ePOS SDK for iOS) that
  supports the dedicated profile"; for Android LE, "contact Epson sales
  company". It is not a generic ESC/POS GATT service.
- **Bluetooth Classic on iOS** is an MFi accessory: External Accessory
  protocol `com.epson.escpos`. An App Store build that declares it is
  rejected unless Epson has registered the app with Apple and given it an MFi
  PPID (Epson's Application Information form, about 5 business days).
- Supports `DLE EOT`, `GS I`, `GS v 0`, `GS ( L` / `GS 8 L`, `GS V`.
- **No built-in buzzer.** The guide has "Connecting the Optional External
  Buzzer" (an accessory); the beep commands are `ESC ( A`, not the `ESC B`
  the NT-861 takes.
- Receive buffer 4 KB (Epson's spec sheet).

## Decisions

1. **A new profile, TM-M30III** (`tmm30iii` on iOS and the Pi, `TM_M30III`
   on Android). Label `TM-M30III`; model name `EPSON TM-M30III`. 576 dots,
   receipt (CUT offered, on by default), ESC/POS only.
   - **BEEP is not offered**: no built-in buzzer, and `ESC B` is not
     Epson's. A saved `beep: true` is ignored for this profile.
   - **STORE THEN PRINT is offered, ~~off by default~~ on by default since
     2026-12-20**, as whole-fax `GS 8 L` blocks (see "Store then print,
     2026-12-20" below). As first built it was off: the 904-row band was
     sized on the ZYWELL and the link was expected to outrun the motor; the
     measurements below showed otherwise.
   - **ROTATE on by default**, as the NT-861: the same top-exit body (the
     NT-861 copies it). Not checked on an Epson; ROTATE turns it off.
   - **No XON/XOFF.** That is a serial setting on Epson; TCP and RFCOMM
     carry their own flow control.
2. **Network**: `GS I 66` containing `EPSON` and `GS I 67` containing
   `TM-M30III` is the TM-m30III (this includes the TM-m30III-H, which
   answers `TM-m30III-H`). ZYWELL/P80 stays the NT-861; any other answer
   stays ESC/POS 80MM. The NT-861 answers `ZYWELL` and `P80-Serials`
   (`devices/netum-nt-861/README.md`), so the two do not collide.
3. **Bluetooth names**: `TM-M30III_` or `TM-M30III-H_` followed by
   characters (upper-cased) is the Epson. Exactly `TM-m30III`, or the NETUM
   names, stays the NT-861. A name ending `-L` is the Epson's LE side, which
   the app cannot drive: it is not listed (`looksLikePrinter` false).
4. **Android**: the Epson is reached over Classic RFCOMM (SPP), the
   transport the CTP500 and NT-861 already use; pairing in the phone's
   Bluetooth settings first, as for any Classic printer.
5. **iOS Bluetooth is not built now.** It needs an External Accessory
   transport and the MFi PPID before any App Store build can declare
   `com.epson.escpos`. Tracked as a `user-action` issue for the Epson
   application; the transport is built once the PPID is on file. Until then
   an iPhone reaches the TM-m30III over the network only, and the Bluetooth
   list shows nothing for it (as today: it advertises no generic LE service).
6. **Pi**: `profile_for` picks `tmm30iii` the same way as the apps, and the
   profile list in `pi/README.md` gains it.
7. **Old saved printers**: a printer saved as ESC/POS 80MM keeps that
   profile; the next CHECK or a re-add reads `GS I` again and does not
   rewrite a saved profile. A Bluetooth printer saved with a
   `TM-m30III_…` name and the NT-861 profile keeps what is saved too.

## Tests

Both apps and the Pi: identity → profile (`EPSON`/`TM-m30III` →
TM-M30III, `EPSON`/`TM-m30III-H` → TM-M30III, `EPSON`/`TM-T20` →
ESC/POS 80MM, `ZYWELL`/`P80-Serials` → NT-861); name → profile
(`TM-m30III` → NT-861, `TM-m30III_A1B2C3` → TM-M30III,
`TM-m30III_A1B2C3-L` not a printer); the job for the TM-M30III with
CUT on and BEEP set (no `1B 42`); the fake network printer answering
`_EPSON\0` and `_TM-m30III\0` is added as TM-M30III.

## As built

- **Re-adding keeps the saved model.** `PrinterBook.add` (both apps) keeps
  the saved profile when the same printer is added again; Android's also
  keeps STORE THEN PRINT, as iOS's already did. Before this, Android's took
  the new profile, which would have rewritten decision 7's old printers.
- **Android's network rule** also took any identity matching a NETUM name
  (`forName`) as the NT-861, so `EPSON`/`TM-m30II` was the NT-861 there.
  Now any `EPSON` that is not a TM-m30III is ESC/POS 80MM, as on iOS and
  the Pi.
- `TM-m30III_` with nothing after the underscore is not an Epson serial: it
  stays the NT-861.
- The Pi has no Bluetooth, so the name rules are the apps' only; its tests
  cover the identity rule, the job, and a fake printer on TCP.
- The beep rule is a profile property (`beeps`): MORE SETTINGS hides BEEP
  and its note line, and the job drops `ESC B` whatever the saved switch.
  `storesBandsByDefault` (`bands_by_default` on the Pi) holds STORE THEN
  PRINT's default apart from whether it is offered (`storesBands`).

## Store then print, 2026-12-20

Measured on a real TM-m30III (firmware 13.21 ESC/POS) over Wi-Fi, at 3–10
KB/s with stalls of several seconds:

- The app's `GS v 0` in 255-row blocks: lurches (white lines).
- `GS ( L` fn 112 bands of 904 rows, each then `GS ( L` fn 50: fast and
  clean.
- One `GS 8 L` block of 2,048 rows × 576 dots (147,456 bytes of data), then
  `GS ( L` fn 50: printed well in one run.
- One `GS 8 L` block of 4,096 rows (294,912 bytes): accepted; the paper not
  yet reported.

So, both apps:

- **STORE THEN PRINT is on by default for the TM-m30III** (it already was for
  the NT-861). Phomemo M02 family, CTP500, P1 and ESC/POS 80MM keep `GS v 0`:
  they have no `GS ( L`. A saved TM-m30III from before this change could not
  tell a deliberate off from the old default, so it is switched on (Nicholas
  asked for this default). The switch now records whether it was set by hand
  (`storeBandsSet`), and from then on keeps what was saved.
- **The image goes as `GS 8 L` blocks** of at most `EPSON_STORED_ROWS`
  (`RasterJobs.epsonStoredRows` on iOS) = 2,048 rows, the size seen on
  paper; raise it to 4,096 once that is. Each block:
  `1D 38 4C p1 p2 p3 p4 30 70 30 01 01 31 xL xH yL yH d…`, p = 10 +
  rowBytes × rows (32-bit little endian), then `1D 28 4C 02 00 30 32`. A
  typical fax (~2,250 rows) is 2 blocks. ROTATE turns the whole image before
  it is split. Framing is unchanged (`1B 40`, the image, the footer). The job
  log says `stored-blocks` (`stored-bands` stays the NT-861's).
- **The NT-861 keeps 904-row `GS ( L` bands**: `GS 8 L` of 2,048 rows prints
  garbage on it (`docs/plans/2026-12-13-fast-multi-printer.md`).
- **Cut-short recovery** (`FINISH_CUT_SHORT`) is now sized to the largest
  stored image the app sends: 10 + 2,048 × 72 = 147,466 zero bytes (was
  65,535, the largest `GS ( L`). It still covers the NT-861's band.

## Shown as NETUM NT-861 (fixed 2026-12-20)

A network printer is saved with `NetPrinter.nameFor(profile)`, `TM-M30III`
for this model. The name shown was `modelName(savedName)`, the Bluetooth name
rule, and exactly `TM-M30III` (no `_serial`) is the NT-861's Bluetooth name:
so a network Epson showed as NETUM NT-861. Now a network printer shows its
profile's maker and model (`EPSON TM-M30III`, `NETUM NT-861`,
`ESC/POS PRINTER`); entries already saved display correctly without
re-adding. A Bluetooth printer saved as another known model than its name
says shows that model too. The Bluetooth name rules are unchanged.

**Re-identified on connect.** A build before #110 (2026-12-19) could save a
network Epson as the NT-861. When a network printer is checked (connect,
`DLE EOT 1` plus `GS I 66/67`) and answers EPSON + TM-m30III (or ZYWELL/P80,
the NT-861) while saved as another profile, its profile and name are
updated and logged; its switches stay, and STORE THEN PRINT takes the new
model's default unless it was set by hand. Not per job. This replaces
decision 7 for network printers that answer as one of these two.

## Not verified

No TM-m30III is reachable from Magritte: on 10.0.1.0/24 and 10.0.5.0/24
one host took a connection on 9100 (10.0.1.120, not sent anything), and
Bonjour lists one printer, an HP Color LaserJet M553. Printing on a real one, ROTATE's
default, and stored bands on it are untested.

Since then (2026-12-20) a TM-m30III at 10.0.5.185 was tried by hand (above).
Not verified: the app's own `GS 8 L` jobs on it (the bytes match what was
sent by hand, checked in unit tests only), 4,096-row blocks on paper, and
the re-identification against the real printer.
