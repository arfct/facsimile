# Faxes to addresses nobody has claimed

Asked for by Nicholas in Discord #a-facsimile on 2026-12-13: "Allow sending faxes to people who aren't added yet. They'll receive them when they first sign up, if before they expire."

Until now `POST /api/v1/faxes` answered `404 unclaimed` for a number or email address no machine had claimed, and stored nothing for it (docs/plans/2026-12-12-first-build.md).

## Decisions

1. **The fax is held for the address for the same 99 hours as any fax** (`HOLD_MS` in `server/src/store.ts`). The clock starts when the fax is sent, not when the address is claimed. A machine claimed on the address within that time gets the fax on its first poll; after it, nothing.
2. **The recipient's status is `202`.** `recipients[].status` is 201 (delivered to its machines), 202 (held), or 404 `unclaimed`. The whole send is `404` only when every recipient is 404. Both apps already accept a 202 and map any status but 404 to WAITING, so builds already out need no change: a held recipient is WAITING, then SENDING and OK once claimed, or ENDED when the report goes `404` after the hold.
3. **404 stays for what can never be claimed:** an unknown handle (it names no address, so there is nothing to hold for) and the review address.
4. **One row per held address, table `pending` (`server/migrations/0007_pending.sql`).** The fax, its HTML and photos are stored as for any fax. Claiming the address turns its rows into transmissions to the new machine (`deliverHeld` in `server/src/index.ts`, beside the existing hand-over to a re-claimed number) and deletes them. A second machine on the address finds the fax by that transmission, as before.
5. **A fax is deleted when nothing is open:** no transmission queued or sent, and no `pending` row (`deleteFaxIfDone`). The cron deletes `pending` rows for faxes sent more than 99 hours ago, then deletes those faxes if nothing else is open.
6. **Nothing is sent to the address.** No text, no mail, no invitation. Inviting is a separate decision: an SMS to a number the sender typed costs money and reaches people who never asked for it.
7. **The report lists held addresses** as `pending: [{ to }]`, beside `transmissions`.
8. **Senders stay verified.** Only a verified machine can send at all (`403 unverified`), so held faxes have the same sender check as delivered ones.

## Not decided

- Copy on the compose sheet and the sent roll for a held recipient. Today it reads SENT, then WAITING, the same as a recipient whose phone is off. A distinct status or notice is a client change and a copy change.
- Encrypted faxes (docs/plans/2026-12-12-encrypted-faxes.md) need the recipient's key at send time. An address with no machine has no key, so an encrypted fax can't be held this way. That plan has to choose between sending held faxes unencrypted and keeping `404` for them.
- `201` versus `202` still tells a sender whether an address is claimed, as `201` versus `404` did. The exposure is unchanged.
