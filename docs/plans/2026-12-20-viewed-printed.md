# Viewed and printed, for the sender

Nicholas, 2026-12-20: "Lets add viewed / printed status that shows for the
sender." Branch `sender-receipts`.

## What was there

- A sender's phone keeps a copy of each fax it sends and shows it under
  SENT, with one status line per recipient
  ([sent faxes](2026-12-13-sent-faxes.md)): UNCLAIMED, WAITING, SENDING, OK,
  FAIL, ENDED. It learns them from `GET /api/v1/faxes/{id}/report`.
- OK means the receiving machine confirmed the transmission
  (`POST /v1/transmissions/{id}/printed`). The name is older than what it
  means now. A phone confirms once the fax is saved on its roll
  (`Machine.receive` on iOS), before any printer has touched it. The Pi
  confirms after its printer took the sheet (`pi/facsimile_pi.py`). An Epson
  Server Direct Print machine is confirmed by the server when the printer's
  response file says the job succeeded.
- Once every transmission of a fax is done the server deletes the fax and
  every row about it (`deleteFaxIfDone` in `server/src/store.ts`), keeping
  only its ID and reference in `fax_ids` for 99 hours. The report is `404`
  from then on, and the sender reads that `404` as OK.
- Printing on the phone happens after that: the print jobs
  (`PrintOnce.swift`, `PrintOnce.kt`) end a job `printed`, `unconfirmed` or
  `failed`. Nothing of it reaches the server or the sender.

So a sender sees OK for a fax that reached a phone nobody has opened and
that no printer has printed.

## Decisions

Made by the agent, open to change.

1. **Three steps after the send: DELIVERED, VIEWED, PRINTED.** OK is
   renamed DELIVERED on the sender's roll: it means the recipient's machine
   has the fax. VIEWED: the fax's sheet was on screen in the recipient's app.
   PRINTED: a receipt printer printed it. The line shows the furthest step
   reached, in that order, so a fax printed and never opened reads PRINTED.
   A recipient with several machines on its number (several transmissions
   to one `to`) shows the furthest step of any of them. UNCLAIMED, WAITING,
   SENDING, FAIL and ENDED are unchanged.
2. **What counts as printed.**
   - Phone: a print job for the fax ends `printed` or `unconfirmed` on any of
     its printers. Unconfirmed counts: the whole job went to the printer and
     the printer has no way to answer (most Bluetooth printers). A job that
     ends `failed` reports nothing.
   - Pi (`kind` `bridge`): its confirmation already comes after printing, so
     the server records PRINTED at the same time as DELIVERED.
   - Epson Server Direct Print: the server records PRINTED when the response
     file says the job succeeded, as it confirms the transmission now.
   - A reader (the e-paper pairing) is not a printer and reports nothing.
3. **What counts as viewed.** The fax's sheet is drawn on screen in the
   recipient's app while the app is in the foreground and active, for at
   least one second. The widget, notifications and the Live Activity do not
   count. A MYSELF fax and a review fax report nothing. A fax already
   reported is not reported again.
4. **The server keeps a receipt, not the fax.** New table `receipts`
   (migration `0013_receipts.sql`), one row per transmission, written when
   the transmission ends OK, before `deleteFaxIfDone` runs:
   `transmission` (the ID), `fax_id`, `sender_account`, `to` (what the
   sender gave, as `sentTo` makes it: the number or `~HANDLE`), `machine`
   (the receiving machine), `delivered`, `viewed`, `printed` (milliseconds or
   null), `created` (the fax's send time). No content, no names, and nothing
   the sender did not already know. Rows are deleted 99 hours after the fax
   was sent, by the same cron that expires transmissions. A fax deleted
   because every transmission ended still has its receipts for the rest of
   those 99 hours.
5. **The recipient's machine reports with
   `POST /v1/transmissions/{id}/receipt` `{ "event": "viewed" | "printed" }`**,
   authorised with its machine token. `204` when recorded or already
   recorded, `404` when there is no receipt for that transmission and this
   machine (never delivered, someone else's, or older than 99 hours). The
   first time of each event is kept. A report that fails is retried when the
   app next comes to the front, until the 99 hours are up; pending reports
   are kept in a small file beside the roll (`receipts.json`; on Android, the
   `receipts` shared preferences).
6. **The sender reads them with `GET /api/v1/faxes/{id}/receipts`**, any
   machine of the sending account, answered whether or not the fax itself
   still exists: `{ id, receipts: [{ to, delivered, viewed, printed }] }`,
   times as ISO 8601 or null, one entry per transmission. `404` when the fax
   was not sent from this account or its receipts have expired. The report
   endpoint is unchanged, so builds that already shipped keep working.
7. **When the sender's phone asks.** As today, when SENT is shown or the app
   comes to the front on SENT. It now also asks about faxes whose recipients
   are DELIVERED or VIEWED, until every recipient is PRINTED or the fax is
   older than 99 hours and an hour. A report `404` within 99 hours no longer
   means OK on its own: the receipts call says which step each recipient
   reached. A receipts `404` leaves the line as it was.
8. **The line under a sent sheet** reads `TO <NAME> DELIVERED`,
   `TO <NAME> VIEWED <TIME>` or `TO <NAME> PRINTED <TIME>`, with the time
   as the roll's print lines give it (`PrintOnce.line`). DELIVERED takes no
   time. The lines sit under the paper, on the ground, like the received
   roll's print status, not on the sheet (Nicholas: "put those outside the
   actual printout").
9. **Recipients can turn it off.** A setting on the machine, `RECEIPTS`, in
   the settings sheet (the gear), on by default: `TELL SENDERS WHEN A FAX IS
   VIEWED OR PRINTED`. Off, the machine reports neither event; DELIVERED is
   still recorded, because the delivery confirmation is how the queue works.
   The Pi and Epson machines have no setting: their PRINTED is the delivery.
10. **The privacy policy says so.** `site/privacy.html` gains what a receipt
    holds, how long it is kept, and the setting. It still needs the legal
    read the README lists.

## Not covered

- Faxes sent before this change: their transmissions ended without a
  receipt, so they stay at OK, shown as DELIVERED.
- A recipient who turns receipts off is not distinguishable from one who
  has not opened the app. The sender is not told the setting.
- Viewing on the reader, and printing a fax again later from its menu, after
  the first print was reported.
- No push or notification to the sender when a step is reached; the line
  updates when SENT is next shown.
