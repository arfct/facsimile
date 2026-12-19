# Print each fax once, on the nearest printer

Nicholas, 2026-12-19: "it should reliably print once to the nearest available
printer. Add a status below and outside the preview in app with status."

This replaces section 4 of `2026-12-13-fast-multi-printer.md` ("each printer
that is on gets each fax") and the "default prints every fax, as do printers
with ALSO PRINTS FAXES on" rule of its section 6. The printers that are on are
now the set a fax may print on; it prints on one of them.

Line numbers are those of `origin/main` at `5950ac4`.

## Findings

### A fax can print more than once

1. **Every printer that is on prints every fax.** By design until now.
   iOS `Machine.swift:474-483` queues the fax for every receiver and starts a
   job on each; Android `Printer.kt:886-892` with `PrinterBook.kt` `PrintQueues.add`.
   Two printers on: two copies, always.
2. **iOS: two polls can receive the same transmission at once.** The long
   poll (`Machine.swift:197`) and the short polls (`:232-242`, from a printer
   connect `:556`, a silent push or a background refresh `:271`) do not
   exclude each other; `longPolling` (`:246-248`) is false whenever the app
   is not `.active`, though the long poll's task still runs. A second poll
   while a transmission is out makes the server requeue it as `unconfirmed`
   and offer it again (`server/src/machine.ts`, `offer()`). Both `receive`
   calls pass `store.contains` (`:305`), because rendering awaits between
   the check and the save (`:314-320`), and both call `sendToPrinter`
   (`:326`). If the first copy has printed, the second queues and prints it
   again. Android is not affected: `pollLock` (`Machine.kt:256`) lets one
   poll run at a time.
3. **A job that failed is sent again whatever had reached the printer.**
   iOS `Machine.swift:506-522` tries three times on any error but four
   (`:533-537`); Android `Printer.kt:832-854` on any exception. That includes
   a link lost mid-job (a part fax, then a whole one) and, on the cat
   dialect, "the printer did not say it had printed" after every byte was
   written (`PrinterService.swift:1168`, `Printer.kt:768`): a whole fax, up
   to three times.
4. **The app killed mid-job.** A fax leaves its queue only after the job
   (`Machine.swift:515`, `Printer.kt:855`), so one killed after the last byte
   and before that line prints again at the next connect. Cannot be closed
   from the phone; see "Once" below.
5. **More than one machine on a number.** Each claimed machine gets its own
   copy (guaranteed-delivery decision 4; one `Machine` object per machine in
   `server/src/machine.ts`). Two phones on one number each print. Two phones
   that added the same printer print twice on it. By design ("one phone per
   printer"); not changed here, and not fixable in the client.
6. **Not a duplicate, checked:** a lost confirmation. The server is told
   `printed` once the fax is saved (`Machine.swift:322`, `Machine.kt:311`); a
   fax offered again is confirmed again and not queued (`:305-309`,
   `Machine.kt:297-301`).
7. **Pi.** One printer, printed then confirmed (`pi/facsimile_pi.py:627-637`).
   A job that fails part way is reported failed and comes back whole
   (`:638-642`), on the same printer, after the cut-short bytes. That is the
   rule chosen below for the phones; `pi/` is not changed.

### A fax can fail to print at all

8. **A confirmation that fails after the save loses the fax.** iOS
   `Machine.swift:318-326`: `confirmPrinted` throws at `:322`, so `arrive` and
   `sendToPrinter` never run; the catch reports it failed; the server offers
   it again; it is "already saved" (`:305-309`) and returns. Saved, confirmed,
   never queued for a printer, and not on the roll until the next reload.
   Android the same: `Machine.kt:309-316`, `:297-301`.
9. **One fax that cannot print blocks those behind it.** A queue stops at the
   first failure (`Machine.swift:585`, `Printer.kt:872`). A fax whose image
   cannot be read fails every time and is never taken off
   (`Machine.swift:502-504`, `Printer.kt:822-829`): nothing after it prints
   on that printer again.
10. **No fallback.** A fax waits for the printers that were on when it came.
    Turning a printer off or removing it drops what waited for it
    (`Machine.swift:640-650`, `Printer.kt:522-548`), even with another printer
    there to take it. With one printer per fax, a fax bound to a printer that
    is out of range would wait for it forever.
11. **The failure is not shown.** After the retries the roll says NOT PRINTED
    (`RollView.swift:231-236`, `RollScreen.kt:434-440`); why, and whether it
    will be tried again, is only in the log.

## Decisions

### 1. One list of print jobs

Each received fax has one print job, not one per printer. Stored as
`print-jobs.json` (iOS, app group container) and the `jobs` preference
(Android, `printers` preferences): fax ID to

- `state`: `waiting`, `printing`, `printed`, `unconfirmed` or `failed`;
- `printer` and `printerName`: the printer it is on, was printed on, or is
  held for;
- `held`: true when it may only print on `printer` (decision 3);
- `reason`: the last failure, short;
- `at`: when it printed;
- `tries`: jobs sent or attempted so far.

The first launch with this build turns what waited in the per-printer queues
of printers that are on into `waiting` jobs. Jobs of faxes no longer on the
roll are dropped.

### 2. Once

- **One claim.** A job is taken by one printer at a time: `waiting` to
  `printing` in one step, on the main actor (iOS) or under one lock (Android).
  Anything else that looks (a push, a poll, a background refresh, a printer
  connecting, the worker, the companion service) finds it `printing` or done
  and leaves it.
- **Received once.** A fax is queued for printing only when it is first saved.
  iOS also refuses a transmission another poll is still receiving. A fax
  offered again is confirmed again and never queued again.
- **Queued before confirmed.** The job is written right after the fax is
  saved, before the server is told. A confirmation that fails no longer
  loses the fax (finding 8); the server offers it again and it is confirmed
  then.
- **Marked printed only after the job is sent.**
- **What a failure does depends on how much was sent:**

  | Sent to the printer | Then |
  | --- | --- |
  | Nothing (not connected, no answer, offline, out of paper at the status check) | `waiting`, free: the next nearest printer takes it now; this printer is passed over until it reports ready again or the retry time comes |
  | Part of the job | `waiting`, held for that printer: it has part of the fax on its paper, so the rest of the story stays there. Sent again, whole, after the cut-short bytes, when that printer is next ready |
  | All of it, but the printer did not confirm (cat dialect) | `unconfirmed`: counted as printed, not sent again |
  | Nothing, and it can never work (the image cannot be read) | `failed`: not tried again, and the faxes behind it go on (finding 9) |

- **Retries.** After a failure the list is looked at again 5 s and 15 s
  later. iOS then looks every minute while the app runs. Both also look on
  a printer becoming ready or connecting, the app coming to the front, a
  push, and a background refresh (iOS) or the poll worker and the printer
  appearing (Android). No limit on tries.
- **PRINT in a fax's menu** is the person asking: a new job, free, whatever
  the old one's state. It still prints on one printer.

**Exactly once is not possible.** A receipt printer says little or nothing
back: ESC/POS over Bluetooth has no end-of-job reply, and bytes written are
bytes handed to the radio or the socket, not ink on paper. The trade-off:

- A job fully sent is never sent again by the app: at most once. A printer
  that took every byte and then jammed leaves the fax marked PRINTED (or
  SENT, NOT CONFIRMED). The person uses PRINT.
- A job cut short is sent again on the same printer: at least once, and the
  paper shows a part fax and then a whole one. Never on another printer.
- An app killed between the last byte and the save prints again: on launch a
  job still `printing` becomes `waiting`, held for its printer.
- One machine, one copy. Several machines on a number each print (finding 5).

### 3. The nearest available printer

Candidates are the printers that print faxes: the default machine, if it is a
printer, and every printer with PRINTS FAXES on.

**Available** means the phone can send to it now:

- iOS keeps a connection to every Bluetooth printer that is on, so available
  is connected and ready (or printing: the job waits its turn). A network
  printer is available when its last status check (`DLE EOT 1`) answered and
  was not OFFLINE; it is asked again when a fax comes and it is not ready.
- Android connects when there is something to print, so a printer not
  connected is tried: Bluetooth on and allowed, or a network printer. One
  that does not connect, or answers OFFLINE, sent nothing and is passed over.
- A printer that just failed with nothing sent is not available until it
  reports ready again or the retry time comes.

**Nearest** orders the available ones by what the phone can measure:

1. Connected over Bluetooth now, before anything else: a printer in radio
   range is in the room.
2. Among those, signal strength (RSSI), read when the printer connects and
   after each job. Printers within 10 dB of the strongest count as equally
   near, so two on one desk do not swap from fax to fax. A printer with no
   reading (Bluetooth Classic on Android) comes after those with one.
3. Network printers that answered: reachable, but the phone cannot tell how
   far.
4. Android only: printers not yet connected, tried in this same order.
5. Ties: the default machine, then the printer that printed last, then the
   order they were added.

Every waiting fax that is free goes to the first printer in that order,
oldest first; a held fax goes only to its printer. If no printer is
available the fax waits and the first to become ready takes it.

Turning a printer off or removing it frees what was held for it. With no
printer left that prints faxes, waiting jobs are dropped (the fax stays on the
roll).

RSSI is a rough measure and can be seconds old; a phone carried between two
rooms may pick the room it just left. Nothing better is available without
scanning.

### 4. The status line

Under each received fax on the roll, below the paper and outside it, in the
roll's small uppercase label style. One line per fax with a print job; a fax
with none (received with no printer, or before this build) has no line.

| State | Line |
| --- | --- |
| `waiting`, no failure yet | `WAITING FOR PRINTER` |
| `waiting`, failed, free | `NOT PRINTED: <REASON>. WILL RETRY` |
| `waiting`, held | `CUT SHORT ON <PRINTER>. WILL RETRY` |
| `printing` | `PRINTING ON <PRINTER>` |
| `printed` | `PRINTED ON <PRINTER> 3:42 PM` (with the date when not today: `DEC 18 3:42 PM`) |
| `unconfirmed` | `SENT TO <PRINTER> 3:42 PM. NOT CONFIRMED` |
| `failed` | `NOT PRINTED: <REASON>` |

Reasons are short: `NO PAPER OR LID OPEN`, `NOT CONNECTED`, `BLUETOOTH OFF`,
`DISCONNECTED`, `OFFLINE`, `FAX UNREADABLE`. The NOT PRINTED mark on the
paper goes; the line replaces it. The toggle ALSO PRINTS FAXES becomes PRINTS
FAXES, and the machines page says a fax prints once, on the nearest.

### 5. Server and Pi

No server change: delivery is already once per machine, and the released
1.0 (62) apps are untouched. No Pi change (finding 7).

## Not verified

No printer is on the build machine. The ordering, the claim and the outcome
rules are unit tested; RSSI readings, the cut-short path and the fallback
from one real printer to another are not tested on hardware.
