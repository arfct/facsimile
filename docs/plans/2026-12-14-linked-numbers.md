# Linked numbers

One person, several addresses: fax numbers that are phone numbers, and email
addresses. Each is proven with a code, as a claim is, and linked to the
others. A fax to any of them comes out on every machine of the person's. One
of them is the default for sending: faxes go out from it. Tracked in
[issue #82](https://github.com/arfct/facsimile/issues/82).

## What was there

- A claimed address is the account (`numbers`, migration 0001). Each machine
  belongs to one address (`machines.number`); a fax to the address goes to
  every machine on it.
- A fax is headed with the sending machine's address (`faxes.sender_number`),
  and a poll shows the sender's address and handle from the sending machine's
  row, not the fax's.
- Each address has one handle (`handles`, migration 0005).
- The FAX NUMBER sheet shows the one NUMBER this machine was claimed on.

## Decisions

Made by the agent, open to change.

1. **An account is a group of addresses.** A new table `accounts` (id,
   `send_from`, created) and a column `numbers.account`. Migration 0009 gives
   every existing address an account of its own, with itself as `send_from`.
   An address claimed for the first time gets a new account.
2. **Machines belong to the account through their address.** `machines.number`
   stays the address a machine was claimed on. A fax to any address of an
   account goes to every machine on every address of the account, once per
   machine, however many of its addresses the fax was sent to.
3. **Linking is proven by a code to the new address.** The machine asks for a
   code with `POST /api/v1/verifications`, as a claim does, then sends it to
   `POST /api/v1/account/numbers`. Only a verified machine can link. The token
   of a machine is not proof for another address.
4. **Linking an address that already has an account merges the two.**
   Replaced on 2027-01-01: see "Changed". The code
   proves the address is the person's, so its account's other addresses and
   machines join too. The calling machine's default stays the default.
5. **A linked address gets what was held for it.** Faxes held for an address
   nobody claimed (`pending`), and faxes still held for the merged account's
   machines, go to every machine that does not have them yet.
6. **One default per account, `send_from`.** Any machine on the account can
   change it. Every fax a machine sends is headed with it, and its handle goes
   out as `from.handle`. No per-fax FROM: the API takes no `from`.
7. **A poll shows the fax's sender address and to address, not the machines'.**
   `from.number` and `from.handle` come from `faxes.sender_number`; `to.number`
   from the transmission's `to_number`. A fax sent before this change has the
   address it was sent from in `sender_number` already.
8. **Removing an address leaves it on an account of its own, with no machines.**
   Faxes to it are then held as for any unclaimed address. The last address of
   an account cannot be removed. Removing the default makes the oldest address
   left the default. A machine claimed on a removed address stays on the
   account.
9. **The account's own machines see its addresses in full.** Other machines see
   them masked, as today.
10. **The review account links nothing**, and its address cannot be linked.
11. **Phone numbers follow `ENABLE_PHONE`.** With it off, only email addresses
    can be linked, as only they can be claimed.

## API

Each takes the machine's bearer token and answers the account:

```json
{
  "sendFrom": "margot@example.com",
  "numbers": [
    { "number": "margot@example.com", "handle": "7K3M9QXA2F", "default": true },
    { "number": "+15105550142", "handle": "Q4N8T2VB6R", "default": false }
  ]
}
```

`numbers` is in the order the addresses joined the account.

- `GET /api/v1/account`: the account.
- `POST /api/v1/account/numbers {number, code}`: links the address. 200 with
  the account. 200 also when it is linked already. Errors: `bad-number`,
  `bad-code`, `code-rejected` (403), `unverified` (403), `phone-disabled`
  (403), `review-only` (403), `verification-unavailable` (503).
- `DELETE /api/v1/account/numbers/{number}` (the address URL-encoded): 200
  with the account. `last-number` (409) for the only one, `not-found` (404)
  for an address not on the account.
- `PUT /api/v1/account/default {number}`: 200 with the account. `not-found`
  (404) for an address not on the account.

`POST /api/v1/machines` (claim) answers `sendFrom` and `numbers` as well. A
token claim (`bearer` of a machine already on the account) is allowed for any
address of the holder's account.

## Apps

iOS and Android, the same.

- The machine keeps the account as the server last answered it: `sendFrom`
  and the list, with handles. It is read on claim, on opening FAX NUMBER, and
  after each change.
- Once claimed, FAX NUMBER shows NAME alone above NUMBERS: the FAX NO. field
  and VERIFY are only for the first claim.
- FAX NUMBER's NUMBER row becomes a NUMBERS section: each address in full, the
  default marked `DEFAULT`, and `ADD NUMBER`. Tapping an address opens its
  page: `MAKE DEFAULT` (not on the default) and `REMOVE` (not on the last).
- `ADD NUMBER` asks for a fax number or email address, then the code sent to
  it, with the same fields, resend clock and errors as the claim.
- Faxes go out from the default: the cover sheet's FROM, the `from` party a
  fax is rendered with, and its handle, all use `sendFrom` and its handle.

## Changed

2027-01-01, decided by Nicholas: adding an address takes it, alone, from the
account it was on. It no longer merges the two (Decision 4).

- The other account keeps its other addresses, and its phones move to its
  default. If the address was its default, the oldest address left is.
- If it was the other account's only address, that account ends. Its machines'
  tokens stop working, so they answer `401 unauthorized`, and the apps open
  setup again with a line saying why. Their faxes and printers stay on the
  phone. App builds from before this show an error and need reinstalling.
- The new account gets what is still held for the address. Receipts stay with
  the account that sent the fax.
- Claiming an address at setup is unchanged: the phone joins the others on it.

In the apps, NUMBERS is FAX NUMBERS, DEFAULT is a switch, ADD and CLAIM are
beside the CODE field, and CHANGE FAX NO. is gone.

## Not decided

- A FROM choice per fax.
- Whether removing an address should also remove the machines claimed on it.

## Server

Where the server differs from the above, and why.

- **The account answers addresses in full.** The API example shows one
  masked; Decision 9 and the apps' NUMBERS section need them in full, and only
  the account's own machines are given the account.
- **Removing an address moves the machines claimed on it to the default.**
  A machine is on an account through `machines.number`, so for a machine to
  stay on the account (Decision 8) and the removed address to have none, the
  machine's `number` becomes the account's default after the removal.
- **Linking an address already on the account does not check the code.** A
  retry may bring a code already used; the answer is the account either way.
- **A fax's report and a send retry are the account's.** Any machine of the
  account the fax was sent from (`faxes.sender_number`'s) may read its report
  or retry it, not only machines on the sending address.
- **A poll's `to.handle` is the handle of the transmission's `to_number`**, as
  `to.number` is, falling back to the machine's own.
