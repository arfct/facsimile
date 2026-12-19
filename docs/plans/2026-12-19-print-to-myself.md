# Print to myself

Nicholas, in [#a-facsimile](https://discord.com/channels/840947110262341633/1583855703012024424):
"add support for share sheet, also directly printing to myself. Self sends
just print pure content no headers", then "For sending to myself actually
list the devices I can send to", and, asked which devices, "1, plus more -
locally discovered devices that are clearly valid" (1: this phone's printers,
printed directly, and the account's other machines, through the server).

## What was there

- Both TO pickers offer MYSELF first: this machine's claimed number
  (iOS `RecipientPicker.ownNumber`, Android `RecipientPicker(ownNumber=)`).
  A fax to it goes through the server to every machine of the account, and
  prints like any other: the TTI line, or the cover form picked.
- Both apps take shares: the iOS share extension (FacsimileShare), the
  Android `ShareActivity` with sharing shortcuts for the four most recent
  recipients.

## Decisions

Made by the agent, open to change.

1. **A self send prints the content alone.** A fax whose every recipient is an
   address of the sender's own account is a self send. The server marks its
   transmissions `self: true` on a poll; only the server can, so no one else's
   fax prints without the line that names its sender. The renderer draws a
   `self` transmission on `_bare.html`: the payload, no TTI line, no rule, no
   form. The FORM section is hidden for a self send and the payload goes
   without `data-form`.
2. **MYSELF is a list of devices.** Picking MYSELF opens a second list, the
   devices this person can print on, in three groups:
   - **This phone:** ON SCREEN (kept on the roll, not printed) and each
     printer in MACHINES, on or off. Printed directly: the phone draws the
     sheet with the bundled renderer, keeps it on the roll, and queues it for
     that one printer. Nothing goes to the server.
   - **Other machines:** the account's other machines, from
     `GET /api/v1/account/machines`: those that polled, or were claimed, in
     the last 30 days, most recently seen first. Sent through the server with
     `machines: [id]`, so only that machine receives it.
   - **Nearby:** printers found while the list is open, by the same Bluetooth
     scan and network search ADD MACHINE runs, that are not already in
     MACHINES and are clearly valid: a Bluetooth device whose name or service
     matches a known printer profile (the rank ADD MACHINE marks as a printer,
     not a guess), or a network host that answered the ESC/POS status probe.
     Printing to one adds it to MACHINES switched off (ALSO PRINTS FAXES off,
     not the default), so it prints this fax and nothing else until the person
     turns it on.
3. **A device picked is the TO.** The TO row reads `MYSELF: <DEVICE>`. Sending
   to a local device says PRINTED (or the printer's error) instead of a
   reference number; the fax is not kept in SENT, because it was not sent.
4. **The share sheet offers MYSELF.** Android publishes MYSELF as the first
   sharing shortcut (then up to three recents), so it shows in the system
   share sheet; it opens the compose sheet on the device list. iOS has no
   per-recipient share targets without an Intents donation, so the share
   extension opens on the compose sheet as before, with MYSELF and its device
   list first in TO.

## API

- `GET /api/v1/account/machines` → `{machines: [{id, name, kind, number, seen?}]}`:
  the calling machine's account's other machines, seen or claimed in the
  last 30 days. `seen` is an ISO date, written by a poll at most hourly
  (migration 0010).
- `POST /api/v1/faxes` takes `machines: [id, ...]`: only those machines
  receive it. Each must be a machine of the sender's account, and every `to`
  an address of it; otherwise 400 `bad-machines` or `not-own`.
- A poll's transmission carries `self: true` when the fax's sending address and
  the recipient address are in one account.

## Not done

- iOS share targets per recipient (Intents donations, `INSendMessageIntent`).
