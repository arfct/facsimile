# Deep links to a person

A link that opens the Facsimile app on one person: a fixed prefix, then an
identifier and a name. Written 2026-12-12 from Nicholas's request in the
Discord thread; tracked in [issue #22](https://github.com/arfct/facsimile/issues/22).

Items marked **Proposed** are defaults until Nicholas
settles them.

## Decisions

From Nicholas, 2026-12-12:

1. **The apps open deep links.** iOS and Android both.
2. **The first use is adding a person to reply to.** Other uses may follow.
3. **Links print on cover sheets,** on some sheets and not others.
4. **One format.** A standard prefix, then the person's identifier and name.
5. **The links must be secure.** The identifier is a handle, not the number (below).
6. **A sheet shows the link both ways:** as a QR code and as text.

## Why the identifier is not the number

The paper masks numbers. A transmission carries `+151****0188`, never the
whole number (`mask()` in `server/src/index.ts`), so a recipient holding a
sheet cannot fax the sender back. A link that carried the number would print
it in full on the same sheet and undo the mask. Decision 2 is the case the
mask makes impossible today.

Each claimed address gets a **handle**, an opaque identifier
that stands for it. A link carries the handle; anyone holding it can fax the
address and never learns it.

| | Handle (chosen) | The number itself |
|---|---|---|
| What the link reveals | Nothing beyond the name | The whole number or email address |
| Server work | A table, a field on the claim, `to` accepting a handle | None |
| Works for an unclaimed number | No: only a claimed address has a handle | No: a fax to an unclaimed number is `404` already |
| Revoking | Possible later: issue a new handle | Changing the number |

## The format

```
https://facsimile.fyi/to/<handle>/<name>
facsimile://to/<handle>/<name>
```

- **The `https` form is the standard one.** It is what prints and what is shared. It opens the app through Universal Links and Android App Links, and the website when the app is not installed.
- **The `facsimile://` form** has the same path. The apps use it among themselves (widget taps, shortcuts); it is never printed, because a phone without the app does nothing with it.
- **`to` is the kind.** The first segment names what the link is. `to` is the only kind for now; a later use (a link to one fax, an invitation) takes its own word and leaves `to` alone. **Proposed** word: `to`, as on the sheet's `TO` field.
- **The handle** is 10 characters of Crockford base32 (`0-9` and `A-Z` without `I`, `L`, `O`, `U`): 50 bits from `crypto.getRandomValues`, made by the server, stable for the address. Anyone who has one can fax the address, so it must not be guessable: at 50 bits there are 2^50 handles for each claimed address. Read case-insensitively, with `I`/`L` as `1` and `O` as `0`, as Crockford prescribes.
- **The name** is the sender's machine name, upper case, percent-encoded, 32 characters at most (the limit `POST /machines` already applies). It is a label, not a credential: the app saves it as the person's name, and the user can change it. A link with no name opens with the name field empty.
- **Upper case throughout** lets a QR code use alphanumeric mode. `HTTPS://FACSIMILE.FYI/TO/7K3M9QXA2F/MARGOT` is 42 characters: version 3 at level M (29 modules square) in either mode, since version 3 holds 61 alphanumeric or 42 bytes. With a 32-character name the link is 68: version 4 (33 modules) in alphanumeric mode, version 5 (37 modules) in byte mode. The server and both apps treat the path case-insensitively.

## The server

- **Migration:** `handles (handle TEXT PRIMARY KEY, number TEXT NOT NULL UNIQUE REFERENCES numbers (number), created INTEGER NOT NULL)`.
- **Issuing:** `POST /api/v1/machines` returns `handle` beside `id` and `token`, making one when the address has none. Machines claimed before this get theirs from the same code path on their next poll, which also returns it.
- **Sending to a handle:** an entry of `to` in `POST /faxes` may be `~` followed by a handle. The server resolves it to the address and treats it as that address. An unknown handle is `404` for that recipient, as an unclaimed number is.
- **No lookup.** There is no endpoint that turns a handle into an address or a name. The report's `to` gives back the `~handle` the sender used, not the address.
- **Transmissions** gain `from.handle`, so the receiving app can reply from the roll and the form can print the link.
- **Without the app:** `GET /to/<handle>/<name>` on `facsimile.fyi` serves a page in the site's look: the name, one line on what Facsimile is, and where to get the app. No script, as on the rest of the site. The name is checked against the 32-character rule and escaped; an unknown handle gets the same page, so the page tells nobody whether a handle exists.
- **`/.well-known/apple-app-site-association`:** app ID `TVA9Z8LD95.com.artifact.facsimile`, component `/to/*` with `caseSensitive: false`, served as `application/json`.
- **`/.well-known/assetlinks.json`:** package `com.artifact.facsimile` and the SHA-256 fingerprints of the Play app signing key and the upload key. Magritte has neither (`android/keystore/` is absent), so a person reads them from the Play Console; the file ships with the debug key's fingerprint only until then.
- `print.facsimile.fyi` answers none of these paths, as it answers none of the site's pages.

## The apps

Both apps, the same behaviour.

- **iOS:** `applinks:facsimile.fyi` in the app's associated domains and `facsimile` in `CFBundleURLTypes`; SwiftUI's `onOpenURL` handles both forms.
- **Android:** an intent filter on `MainActivity` with `android:autoVerify="true"` for `https://facsimile.fyi/to/`, and one for `facsimile://to/`.
- **One parser per app,** in `Shared/` on iOS, with the same fixtures in both test suites: the two prefixes, upper and lower case, a missing name, a name with spaces and accents, a 33-character name, a bad handle, an unknown kind. An unknown kind or a bad handle opens the app and does nothing else.
- **The add sheet.** A link opens a sheet over the roll: the name in an editable field, the handle under it in small type, and two actions. **Proposed** labels: `ADD` saves the person; `FAX` saves them and opens the compose sheet addressed to them.
- **Saved people** live in the app group beside the recents, in `people.json` (iOS) and the same file in the app's storage (Android). The recipient picker lists them in their own section after `MYSELF`. **Proposed** heading: `PEOPLE`. A saved person has a handle and a name and no number; nothing is written to the phone's contacts.
- **Reply from the roll.** Long press on a fax (the house rule: no `...` buttons) offers `REPLY`, which opens the compose sheet addressed to `~<from.handle>` with the sender's name, and `ADD SENDER`, which opens the add sheet.
- **Before setup,** a link is kept and the add sheet opens once the machine is claimed.

## Cover sheets

**Proposed:** a sheet prints the sender's link when the sender ticks the reply check box (`reply` on `standard` and `stamp`). Other sheets print none.

- Both a QR code and the link as text (decision 6). The code for a phone camera; the text for a person typing it, in Roboto Mono at the footer caption's size.
- The template draws it from `from.handle` and `from.name`; the payload still holds no URL, so the payload rules in the first-build plan stand.
- The QR code is made in the renderer page by a vendored encoder (no network, as the page's Content Security Policy requires), at a whole number of dots per module so it stays sharp at 1-bit: 6 dots a module at 384 dots makes a version 3 code 174 dots square, and version 4 198, plus the quiet zone.
- Its place on each form and the wording of the text line go into `cover-sheets.md` and `wording.md` when the form changes, and on the Figma board.

## Phases

Each ends in a test that runs.

1. **Server.** Handles, `~` in `to`, `from.handle`, the page, both `.well-known` files. Exit test: vitest covers a claim returning a handle, a fax to `~handle` arriving at every machine on the address, an unknown handle `404`, the report not giving the address back, and both `.well-known` bodies.
2. **iOS.** Entitlement, scheme, parser, add sheet, `PEOPLE`, reply from the roll. Exit test: the parser's fixtures in `FacsimileTests`; `xcrun simctl openurl booted <link>` on the simulator, with a screenshot of the add sheet and of the picker listing the person.
3. **Android.** The same. Exit test: the same fixtures as unit tests; `adb shell am start -a android.intent.action.VIEW -d <link>` on the emulator, with the same two screenshots beside the iOS ones.
4. **Cover sheets.** The QR code and the text line on `standard` and `stamp`. Exit test: a render at 384 dots, and the code read back from that 1-bit PNG by a decoder.

## Open

1. The kind's word: `to` (Proposed).
2. Which sheets print a link: when reply is ticked (Proposed), on every sheet, or chosen per fax.

## Not verified

- Whether the iOS camera opens an upper-case `HTTPS://` link as a Universal Link rather than in Safari.
- Whether App Links verification accepts an `assetlinks.json` served by the Worker on a custom domain; Cloudflare's static assets serve `.well-known` paths, but this repo has never served one.
- Whether a 6-dot module QR code scans off thermal paper. Nothing has been printed (see `cover-sheets.md`).
- The Play signing key's fingerprint. Without it, App Links verify only for debug builds.
