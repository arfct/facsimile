# Fax states, the notification question and the address

Nicholas, 2026-12-29: the states are Transmitting, Waiting for receiver,
Delivered, Printed, Seen, and an error if any; notifications are asked for
after sign in, not at first launch; the destination number or address shows
after the name. Changes decisions 1, 2, 7 and 8 of
[viewed and printed](2026-12-20-viewed-printed.md) and decision 10 of
[push](2026-12-14-push.md).

## States

| Shown | When | Stored as |
|---|---|---|
| `TRANSMITTING` | The phone is sending to the server | compose sheet, Live Activity |
| `WAITING FOR RECEIVER` | The server holds it | `waiting`, `sending` |
| `DELIVERED` | Any one of the recipient's machines downloaded it | `ok` |
| `PRINTED` and the time | A machine reported a print | `printed` |
| `SEEN` and the time | It was on screen in a recipient's app | `viewed` |
| `ERROR: UNCLAIMED` | No machine has the address | `unclaimed` |
| `ERROR: NOT DELIVERED` | It expired after 99 hours | `fail` |
| `ERROR: OUTCOME UNKNOWN` | It is gone from the server, outcome lost | `ended` |

- `SEEN` is now the last step. A fax both printed and seen reads `SEEN`, and
  the sender's phone asks until then or until the hold ends.
- A job the printer was asked about and did not confirm no longer reports
  `PRINTED`.
- ESC/POS printers over Bluetooth, network printers and the Pi still report
  `PRINTED` once every byte is sent: they give no answer after the job.
- The stored values and the server's `viewed` and `printed` events are
  unchanged, so older records and builds keep working.
- The Dynamic Island's compact view and Android's status chip keep `SENDING`:
  `TRANSMITTING` does not fit.

## Recipients, not machines

Nicholas, 2026-12-29: "We should just know that it was delivered to any one
recipient, independent of which devices they have."

The server answered a sender with one entry per machine of the recipient, which
told how many they have, and with the machine's own failure text. The send, the
report, the receipts and the delete now answer per recipient: delivered once any
machine has it, failed only when all have, each time the first on any machine.

## Notifications

Asked once, when a number is claimed. An already claimed machine that was never
asked is no longer asked at launch: the `NOTIFICATIONS` switch asks.

## Address

`TO DAN +1 415 555 0188`: under a sent sheet, in the compose sheet's TO row and
in the Live Activity or notification. With no name, the address alone.
