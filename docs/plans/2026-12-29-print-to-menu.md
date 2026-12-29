# PRINT TO… in a fax's menu

Nicholas, 2026-12-29: "add print to… as an option for the context menu and
choose which. Print should show its target too in a subtitle." Branch
`print-to-menu`. Both rolls, iOS and Android.

## Decisions

1. **PRINT names its target** under it: the printer the fax would go to now,
   by the order in `2026-12-19-print-once-nearest.md`. With none available it
   names the only printer that prints faxes, or says NEAREST PRINTER when
   there are several. PRINT still goes to the nearest: when the named printer
   fails with nothing sent, the next nearest takes the fax, and the line under
   the fax says where it printed.
2. **PRINT TO… lists every saved printer**, on or off, with how it is (READY,
   NOT CONNECTED, OFF) and a network printer's address. It shows when there is
   a choice PRINT does not make: more than one printer, or one that is off. A
   printer BY SERVER is not listed: the server prints on it, not the phone.
   iOS opens a submenu; on Android the open menu turns into the list.
3. **The fax prints on that printer alone**, once, through the claim MYSELF
   uses (`2026-12-19-print-to-myself.md`). One that is on and fails keeps the
   fax waiting for it; one that is off is connected for the job, and a failure
   ends it.
4. **A chosen printer is never swapped for another.** The job is marked
   `chosen`. Before this, a MYSELF job that failed a second time with nothing
   sent was freed for the nearest printer. Turning off or removing the chosen
   printer fails the job. Its line is `NOT PRINTED ON <PRINTER>: <REASON>.
   WILL RETRY`, where a held job said CUT SHORT even with nothing sent.
5. **Neither item shows while the fax is printing**, as DELETE does not.
