# Print sent faxes; delete either kind

Nicholas, 2026-12-21: "Allow printing of sent items. Allow deletion of
either. Deleting undelivered items removes from the server." Branch
`sent-print-delete`.

## Goal

On the phone's roll, a sent fax gets the same long-press menu a received
fax has, with PRINT. Both rolls get DELETE. Deleting a sent fax that has
not reached every recipient also deletes it from the server, so the
recipients still waiting never get it.

## Decisions

1. **PRINT on a sent fax** prints the drawn sheet (`sent/<id>.png`) once,
   on the nearest printer, through the same print-once queue as PRINT on a
   received fax (`docs/plans/2026-12-19-print-once-nearest.md`). It shows
   only when a printer is enabled and the sheet has been drawn. The sheet is
   the one the recipient got, with the TO field as the sent-faxes plan
   describes it. Printing a sent fax sends no receipt: receipts are for the
   recipient's events.
2. **The SENT roll's status lines** stay under the paper. A sent fax being
   printed shows the print status the received roll shows, under the paper
   above the `TO` lines.
3. **DELETE** is the last item of the long-press menu on both rolls, with
   iOS's destructive role, and acts at once with no confirmation. It removes
   the fax's files from the phone: on RECEIVED the saved fax and its image;
   on SENT the record, HTML, JPEGs and PNG. A print job waiting for it is
   dropped; DELETE is not offered while the fax is printing.
4. **Deleting a received fax** changes nothing on the server: the server
   deleted its copy when the fax was delivered. A VIEWED or PRINTED report
   still waiting to be sent for it is dropped.
5. **Deleting a sent fax** with any recipient not final (WAITING, SENDING,
   or held for an unclaimed address) calls
   `DELETE /api/v1/faxes/{id}` with the machine token. A fax whose
   recipients are all final (DELIVERED, VIEWED, PRINTED, FAIL, UNCLAIMED,
   ENDED) is deleted from the phone only, and the call is still made when
   the fax is under 99 hours old, to delete its receipts.
6. **`DELETE /api/v1/faxes/{id}`**, for any machine of the account the fax
   was sent from, as `report` authorises:
   - Each transmission still `queued` is removed from its machine's queue
     (the Machine Durable Object) and ended `FAIL` with reason `deleted`.
   - Each `pending` row (an unclaimed address) is deleted.
   - A transmission already `sent` (out to a machine) cannot be recalled:
     the machine has the fax. It finishes as it would.
   - The fax's receipts are deleted.
   - Then `deleteFaxIfDone` deletes the content and rows as for any fax
     whose deliveries are over; when a transmission is still `sent`, that
     happens when it finishes.
   - Answers `200 { deleted: <n cancelled>, out: <n still out> }`, where
     cancelled counts queued transmissions and held addresses (amended
     2026-12-21: the plan did not say whether a held address counts); `404`
     when the fax is not this account's or it and its receipts are already
     gone, which the phone treats as done. A fax whose rows are gone but
     whose receipts are not answers `200 { deleted: 0, out: 0 }` (amended
     2026-12-21, so the call decision 5 makes for receipts is not a `404`).
7. **Offline**: the phone deletes its copy at once and keeps the fax ID in
   a list of server deletes to make, retried as receipt reports are (on
   launch, on coming to the front, after a poll) until the server answers
   `200` or `404`, or 99 hours after the fax was sent. (Amended 2026-12-21:
   a fax with a recipient not final is kept and asked about for the hour of
   the server's expiry slack beyond the 99, 100 hours in all, as the sent
   roll's own status checks are; after that the server has expired it and
   no call is made.)
8. **Pi** has no roll and no menu; nothing changes there.

## Not covered

- A recipient whose phone already took the fax (`sent`) keeps it, and when
  it confirms, a receipt for it is written after the delete.
- A recipient's lock-screen push that went out before the delete still
  shows; opening the app finds nothing new.
- No undo.
