# Sent faxes on the phone

Nicholas, 2026-12-13: "Add the ability to switch to sent and received on
phone." Branch `sent-roll`.

## Goal

The roll shows the faxes this phone received. A switch at the slot,
**RECEIVED | SENT**, shows instead the faxes this phone sent: the same
sheets, drawn by the same renderer with the header as it prints, and under
each one its recipients and how far each delivery got.

## How it works

### Keeping a copy

`Sender` (iOS `ios/Shared/Sender.swift`, Android `Sender.kt`) is the one
path every send takes: the iOS share extension and the app's FAX sheet
(`Composer`), the Android FAX sheet and share target, and the `send_test`
debug hooks. After `POST /api/v1/faxes` answers `200`/`201`, it writes a
copy to the store beside the received faxes:

    sent/<id>.json      the SentFax record
    sent/<id>.html      the HTML exactly as posted
    sent/<id>-<n>.jpg   the JPEGs exactly as uploaded, in order
    sent/<id>.png       the rendered sheet, once the app has drawn it

`<id>` is the fax ID the phone made (the client UUID). The record holds the
reference number, the date sent, this machine as the sender (name, masked
number, handle), and one entry per recipient: the address sent to (number,
email address or `~HANDLE`), the name picked, and a status. A failure to
write the copy is logged and does not fail the send. A send the server
refuses (`404 unclaimed` for every recipient, `403`, network errors) is not
kept: nothing was sent.

On iOS the store is the app group container, so a fax sent from the share
extension is in the app's SENT on its next reload.

### Drawing

The share extension has no renderer, so the copy is kept as HTML and JPEGs
and the app draws it: when SENT is shown, each sent fax without a PNG goes
through `FaxRenderer` with a transmission built as the server builds one:
`{ id, ref, from, to, date, html, photos }`, `from` this machine with its
number masked as `mask()` in `server/src/index.ts` masks it (`+151****0142`,
`m***@example.com`), `to` the first recipient (name picked, address masked;
a handle as `~HANDLE`, since the phone does not know the address behind it).
The PNG is saved and the record gets its size. The sheet is the one the
recipient got, except the TO field, where the recipient's machine prints its
own name.

### Status

The server already has `GET /api/v1/faxes/{id}/report` (server/README.md,
"Sending"), authorised with the machine token, for the sender's own number.
No server change.

- Send time: each recipient gets the status from the send response's
  `recipients`: `404 unclaimed` is **UNCLAIMED** and final; the rest
  **WAITING**, including `202`, an address held until someone claims it
  (docs/plans/2026-12-13-fax-before-signup.md).
- When SENT is shown, each fax with a recipient not final is reported on.
  Transmissions are grouped by `to` (a number with two machines has two):
  any `FAIL` is **FAIL**, all `OK` is **OK**, any out to a machine (`sent`)
  is **SENDING**, else **WAITING**.
- `404`: the server deletes a fax's records once every transmission is done.
  A transmission ends `FAIL` only when it expires 99 hours after sending
  (`expire` in `server/src/machine.ts`); a machine's `failed` report puts it
  back in the queue. So a `404` within 99 hours means every recipient printed
  it: **OK**. A `404` after that means it is gone and its outcome is not
  known: recipients not already OK become **ENDED**.
- A fax older than 99 hours and an hour is not asked about; its recipients
  not final become **ENDED**.
- Network errors leave the statuses as they were.

### The switch

iOS: a segmented control in the slot housing, between FAX and the gear.
Android: the closest match, a two-segment pill in the same place. Copy
`RECEIVED` and `SENT`. The SENT roll keeps the roll's order: the newest
fax nearest the slot, where the roll opens, so the newest is seen first.
Under each sent sheet, on the ground below the paper as the received roll's
print status is (amended 2026-12-20; it was on the paper fed after it):
`TO <NAME>` and the status, one line per recipient. Sent faxes do not print, on screen or on a
receipt printer, and have no long-press menu. (Amended 2026-12-21: a long press on a sent fax
offers PRINT, once on the nearest receipt printer through the same print jobs, and DELETE; see
docs/plans/2026-12-21-print-and-delete.md. They still do not play the on-screen print.) An empty SENT says
`NO FAXES SENT`.

## Data kept, and bounds

The received faxes are not pruned on either platform today (FaxStore has no
pruning; they are removed only by a reset). Sent faxes carry their photos,
so they are bounded: the store keeps the newest 100 sent faxes and deletes
the files of older ones each time it saves one. A reset deletes them all.

## Not covered

- **Faxes sent before this change cannot appear:** no copy was kept, and the
  server has no listing of a machine's sent faxes.
- Faxes sent from another phone on the same number do not appear.
- A machine set up again on another number gets `404` for faxes sent from
  the old number, which reads as OK within 99 hours.
- The TO field on the drawn copy shows the name picked and the masked
  address (or `~HANDLE`), not the recipient machine's own name and number.
- Status refreshes when SENT is shown or the app comes to the front while on
  SENT; there is no background refresh and no notification of delivery.
