# First build: the server and the iOS app

The plan for the first code in this repository: one Cloudflare Worker and one
iOS app with a widget and a share extension. Written 2026-12-12 from Nicholas's
instructions in the Discord thread. It builds on
[issue #3](https://github.com/arfct/facsimile/issues/3) and its
[protocol comment](https://github.com/arfct/facsimile/issues/3#issuecomment-7653163747),
and replaces them where the two differ.

Nothing here is deployed. The first build runs on `wrangler dev` and the iOS
Simulator.

## Decisions

From Nicholas, 2026-12-12:

1. **The payload is HTML.** A fax travels as a small HTML fragment. It names a template and carries only what the template doesn't already hold.
2. **Text is pixelated by CSS.** The renderer is a web page. Its stylesheets produce the 1-bit look.
3. **The iOS app is a feed, as a printer is.** It shows the faxes this phone received as one roll of paper.
4. **A widget extension** shows a preview of the latest fax received.
5. **A share extension** sends content from other apps.
6. **Sounds and a printing animation** play when a fax arrives.

7. **Claiming a number is the whole account.** Anyone can fax any number they know. There are no Connections, pairing codes or invitations.

8. **Recipients come from the phone's contacts.** With no Connections, a contact's phone number is the address, so the app asks for contact access.

Decision 7 replaces the Connection and Pairing code records and the "Who can
fax you" section in issue #1.

Decision 3 changes a decision in [issue #1](https://github.com/arfct/facsimile/issues/1):
"On a phone the widget holds the only copy until it is torn off, and the app
keeps no roll." The app now keeps a roll. The roll is on the phone only. The
server still deletes a fax's content when the machine confirms it.

Carried over from the thread: the receiving machine renders; 1x is 192 units
wide; bridges and phones come before printers that poll the server themselves.

## Layout of the repository

| Path | Holds |
|---|---|
| `server/` | The Worker: `src/`, `migrations/`, `test/`, `wrangler.jsonc`, `package.json` |
| `server/public/` | Static assets the Worker serves. The iOS app bundles a copy at build time. |
| `server/public/render/` | The renderer page |
| `server/public/forms/` | One HTML template and one stylesheet per form |
| `server/public/fonts/` | Roboto Flex and Roboto Mono, with their OFL licences |
| `ios/` | `project.yml` for XcodeGen, and the three targets' sources |
| `tools/` | `fit.py`, and the script that makes the sounds |

## The payload

A fax's content is one HTML fragment, 16 KB at most, with one root element:

```html
<article data-form="stamp" data-checks="reply">
  <h1>Noodles</h1>
  <p>Thursday at 12:30? The place with the long tables.</p>
  <img src="photo:0">
</article>
```

- `data-form` names a template under `/forms`. The template holds the masthead, the fields, the check boxes, the chart and the footer. The payload holds none of them.
- Without `data-form` the fragment is drawn with the base stylesheet alone, under the TTI line. Shared links and photos use this.
- `h1` is the `RE` line. Everything after it is the message.
- `data-checks` lists the check boxes that are on, by the names the template gives them.
- `img` is allowed only as `photo:N`, the Nth photo uploaded with the fax.
- Names, numbers, the date, the reference and the page count are not in the payload. The server puts them in the transmission, and the template draws them.

### What a payload may contain

| | Allowed |
|---|---|
| Elements | `article`, `h1`, `h2`, `h3`, `p`, `br`, `hr`, `b`, `strong`, `i`, `em`, `u`, `s`, `small`, `ul`, `ol`, `li`, `blockquote`, `pre`, `code`, `table`, `tr`, `th`, `td`, `img` |
| Attributes | `data-form` and `data-checks` on the root; `src` on `img`, matching `photo:<digits>`; `class`, holding names from the base stylesheet's published list |
| Refused | Every other element and attribute, including `style`, `script`, `link`, `iframe`, `svg`, `a`, event handlers and any URL |

The Worker filters to this list when it accepts a fax, and rejects a fax over
16 KB after filtering. The renderer filters again before it draws, and its page
sets a Content Security Policy that allows no network request and no inline
script. A payload is another person's text drawn inside the recipient's app,
so both checks stay.

## The renderer

`server/public/render/` is one page with no build step. A machine loads it,
hands it a transmission, and gets back a sheet drawn at its own width.

```js
// Resolves when fonts are loaded, fitted lines are solved and photos are dithered.
await window.facsimile.render(transmission, { dots: 384, photos: [url, ...] })
// -> { width: 384, height: 1260 }
```

- The page lays the sheet out 192 units wide and scales it by `dots / 192`, so one layout serves 2x and 3x. Rules given as "1 dot" in the design system are one device dot at every scale.
- After `render` resolves, the document is exactly `dots` CSS pixels wide and `height` tall. The machine captures it at one image pixel per CSS pixel.
- In a `WKWebView` the page also posts `{ width, height }` to the `facsimile` message handler.
- **Pixelated text.** The stylesheets make the sheet black and white with no grey. The first method to try is an SVG threshold filter applied from CSS; the method chosen and what was rejected are recorded in `server/public/render/README.md`. The machine thresholds its capture as well, so a browser that ignores the CSS still prints 1-bit.
- **Fitted lines** are solved in the page: bisect `font-variation-settings: "wdth"` until the line's ink is the target width, with the steps and limits in [`cover-sheets.md`](../design/cover-sheets.md).
- **Photos** are dithered in the page at the machine's dots, with Atkinson dithering.
- **Templates.** `/forms/<form>.html` holds a `<template>` whose slots are named for the transmission's fields; `/forms/<form>.css` styles it. The first build has the base sheet and forms `01 Standard`, `05 Addressed` and `10 Stamp`. Every fixed string comes from [`wording.md`](../design/wording.md).

## The wire

Both sets of paths are served on any hostname, so `wrangler dev` needs one
origin. In production `/api/v1` is on `facsimile.fyi` and `/v1` is on
`print.facsimile.fyi`.

### Accounts

A claim is proven by a code sent to the number, and only a machine on a
verified number can send (Nicholas, 2026-12-12). This settles decision 1 in
issue #3: the phone number, by SMS code. The Worker makes the code and texts
it through Twilio Messaging from a verified toll-free number, not Twilio
Verify (Nicholas, 2026-12-12): a US text costs $0.0118 to $0.0133 that way
against $0.0618 to $0.0633 for a completed Verify signup, whose $0.05 is
charged only on a correct check. Verify's custom codes cost more: $0.05 on
every code sent. Prices from Twilio's pricing pages, read 2026-12-12.

Changed 2027-01-01 (Nicholas): until the toll-free number is approved for
codes, Twilio Verify carries the code as a custom code. The Worker still makes
and checks it. `SMS_DELIVERY` changes to Programmable Messaging later, or to
Telnyx Verify, which carries the same code. The
settings, limits and steps are in `server/README.md`, "Texting codes", which
replaces what the points below say of secrets and limits.

| Step | Request | Response |
|---|---|---|
| Ask for a code | `POST /api/v1/verifications` with `number` | `202`. The Worker texts a six-digit code to the number. |
| Claim | `POST /api/v1/machines` with `name`, `number`, `kind` (`phone` or `bridge`), `width` and `code` | `201` with the machine's `id` and a bearer `token`, stored hashed |

- **A wrong or expired code** returns `403 {"error":"code-rejected"}`. A claim with neither a code nor a token returns `401 {"error":"verification-required"}`.
- **A number that is already claimed** takes another machine with a fresh code: the code proves the same thing the first claim did. That is how a second phone joins.
- **A machine that cannot read a text** (a bridge, a printer) is added with the bearer token of a machine already on that number, and no code.
- **Sending** needs the sender's machine to be on a verified number. Every machine made by the two paths above is; a machine that is not gets `403 {"error":"unverified"}` from `POST /faxes` and `PUT /photos/{id}`. Receiving is not restricted.
- **Limits on asking for codes**, because each one costs money and a script can ask for thousands: 3 an hour for a number and 10 an hour for an address, counted in D1, with `429` beyond that. A code dies at the fifth wrong guess. With no Twilio Fraud Guard, these limits and Twilio's SMS Geo Permissions (only the countries we allow) are the protection against SMS pumping.
- **The server stores only hashes,** as for email addresses: six digits from `crypto.getRandomValues`, a hash in D1, good for 10 minutes, used once, 5 wrong guesses at most. Checking does not call Twilio.
- **Secrets:** `TWILIO_ACCOUNT_SID`, `TWILIO_AUTH_TOKEN` and `TWILIO_FROM` (the toll-free number), as Workers secrets. Texts to US and Canadian numbers are blocked until the number passes Twilio's toll-free verification (free, 3 to 5 business days by Twilio's estimate). Until then `ENABLE_PHONE` is `"false"` and only email addresses can be claimed; the apps say to use one (Nicholas, 2026-12-13). Without them `POST /verifications` returns `503 {"error":"verification-unavailable"}` and nobody can claim a number. Artifact has no Twilio account yet.
- **Local development and tests** set `VERIFY_DEV_CODE` in `.dev.vars`: no text is sent and that code is accepted. The variable is ignored when the Twilio secrets are present, and it is never set in production.
- **The apps** ask for the name and number, send the code, and take the six digits on a second step. iOS offers the code from Messages above the keyboard.
- A machine's token authorises both sending and receiving.
- Any verified machine can fax any claimed number. A fax to an unclaimed number returns `404` for that recipient.

#### Email addresses

An email address works wherever a number does (Nicholas, 2026-12-12). It is
a hidden feature: no label, hint or listing mentions it, and the field is
still called FAX NO.

- **An address is a phone number or an email address.** A value with an `@` is an email address, stored lower-cased. `number` in `POST /verifications` and `POST /machines`, and each entry of `to` in `POST /faxes`, takes either.
- **The code goes by mail,** through Cloudflare Email Sending (the `EMAIL` binding), from `hello@facsimile.fyi`, as the Primer's sign-in page prescribes and as `subpixel`'s `server/signin.ts` does. Twilio is not involved, so claiming by email works without the Twilio secrets.
- **The Worker makes this code itself,** six digits, and keeps only a hash of it in D1: good for 10 minutes, used once, 5 wrong guesses at most. The limits on asking are the same as for a number.
- **Without the `EMAIL` binding,** or when the send fails, `POST /verifications` returns `503 {"error":"verification-unavailable"}`. `VERIFY_DEV_CODE` works for email as it does for numbers.
- **On the paper** the address prints where the number would.
- **In the apps** the FAX NO. fields accept an `@` address when one is typed: at setup, and as a typed recipient. The contact picker lists a contact's email addresses as rows beside its numbers, so a contact with no phone number is listed too (Dan, 2026-12-12); nothing names them as email.
- **Needs:** `facsimile.fyi` onboarded in Cloudflare Email Sending, with the root SPF record.

Mute, block and limits on sending are not designed.

### Sending: `/api/v1`

| Step | Request | Response |
|---|---|---|
| Photos, if any | `PUT /photos/{id}` with a client-made UUID and the image, 2 MB at most | `201` |
| Send | `POST /faxes` with a client-made `id` (UUID), `to` (numbers), `html` and `photos` (IDs) | `ref`, and one transmission per machine: `id`, `to` |
| Report | `GET /faxes/{id}/report` | Per transmission: `to`, `start`, `duration`, `state`, `result` |

### Receiving: `/v1`

| Step | Request | Response |
|---|---|---|
| Poll | `GET /machines/{id}/poll?wait=25` | `200` with a transmission, or `204` |
| Photos | `GET /transmissions/{id}/photos/{n}` | The image |
| Confirm | `POST /transmissions/{id}/printed`, or `/failed` with a reason | `204` |
| Journal | `GET /machines/{id}/journal` | Past transmissions: `from`, `start`, `result`. No content. |

A transmission:

```json
{
  "id": "…", "ref": "FX-000218",
  "from": { "name": "MARGOT", "number": "+15105550188" },
  "to": { "name": "NICHOLAS", "number": "+15105550142" },
  "date": "2026-12-12T09:14:00Z",
  "html": "<article data-form=\"stamp\">…</article>",
  "photos": 1
}
```

The rules from the protocol comment stand: a polled transmission is `sent`; it
becomes `OK` on `printed`, and its content is deleted from R2 then; a `failed`
report or an unconfirmed poll offers it again, three times, then `FAIL`.

### Storage

As issue #3 has it. D1 holds machines, faxes and transmissions without
content. R2 holds each fax's HTML and photos. The `Machine` Durable Object, one
per machine, holds that machine's queue and answers its polls. Bindings are
named `DB`, `CONTENT` and `MACHINE`.

## The iOS app

| Target | Bundle ID | Job |
|---|---|---|
| App | `com.artifact.facsimile` | The roll, setup, rendering |
| Widget | `com.artifact.facsimile.widget` | The latest fax |
| Share extension | `com.artifact.facsimile.share` | Send text, a link or a photo |

iOS 26 minimum, SwiftUI, team `TVA9Z8LD95`, app group
`group.com.artifact.facsimile`. The project is generated by XcodeGen from a
committed `project.yml`.

- **The roll.** One strip of paper, the width of a receipt, on a plain ground. The printer's slot is at the bottom of the screen and the newest fax is nearest it; older faxes are above. Each fax is the 1-bit bitmap the renderer produced, drawn with no smoothing. There is no other chrome in the feed.
- **Receiving.** The app registers as a `phone` machine 384 dots wide. While it is open it polls with `wait=25`. For each transmission it renders in an off-screen `WKWebView` using the bundled copy of `server/public/`, thresholds the capture, saves the PNG to the app group, confirms `printed`, and reloads the widget.
- **Printing animation.** A new fax feeds out of the slot row by row at a thermal printer's pace, pushing the roll up, and ends with a short feed past the tear bar. Then it is torn off: each fax on the roll is its own piece of paper, with the tear bar's teeth along its top and bottom, a gap between it and the next, and a shadow (Nicholas, 2026-12-12).
- **Sounds.** A short handshake tone when a fax arrives, the printer's motor while it feeds, and a cut at the end. They are synthesised by `tools/sounds.py`, so the repository holds no recording it has no licence for. They play in the ambient audio category and follow the silent switch.
- **The widget** shows the latest fax's 2x picture, the 384-dot PNG the app's web view rendered and saved to the app group. Nothing is drawn per widget size (Nicholas, 2026-12-12). WebKit runs in the app, not the extension, as in Quicksilver's Web Page widget.
  - **Medium and large:** each dot is a whole number of device pixels, the largest that fits the widget's width, so the dots stay hard. The sheet is centred and the space beside it is padding. On a 3x phone that is 2 pixels a dot: 768 pixels, 256 points.
  - **Small:** the sheet is scaled down to the widget's width, with smoothing.
  - Every family shows the top of the sheet and cuts off what doesn't fit.
  - **On the glass** (Nicholas, 2026-12-12). The widget's tile is the system's glass, as in Quicksilver's widgets, and the widget paints nothing behind the print. The print is one torn piece of paper set in 14 points from the widget's edges, with a drop shadow around it. A sheet that fits ends in a torn edge; a longer one runs off the bottom. The dot scale is worked out from the width inside the inset.
  - The glass has no public API. `FacsimileWidget/TransparentWidgetBackground.m`, taken from Quicksilver, changes the widget's descriptor through private WidgetKit classes found by name at run time; where a name is missing the widget keeps the standard tile. App Review may object to it.
- **The share extension** accepts text, a URL and images. It asks for a recipient and an optional form, builds the HTML, uploads the photos scaled to 576 pixels wide, and sends. It renders nothing.
- **Recipients** are picked from the phone's contacts, in the app and in the share extension. The app asks for contact access (`NSContactsUsageDescription`) the first time a recipient is chosen. A contact's number is converted to E.164 using the region of the machine's own number, and a contact with several numbers offers each. A number can also be typed. The last recipients faxed are kept in the app group, so the share extension can offer them first.
- **Contacts stay on the phone.** The server receives the one number a fax is addressed to. It is never sent the address book, so the app can't mark which contacts have claimed a number; a fax to one who hasn't returns `404`.
- **Setup** is one sheet: the machine's name and number, and in debug builds the server's address.

### Not in the first build

- **Push.** There is no APNs key for Facsimile. A fax arrives when the app is open, or when iOS runs a background refresh. The widget is as fresh as the app's last poll.
- **Rendering outside the app.** Whether a notification service extension can run a `WKWebView` to render a fax is not tested.
- **A TestFlight build.** The App ID, the App Store Connect record and an icon beyond a placeholder wait until there is a server to point a build at.

## The Android app

Started once the server and the iOS app were checked (Nicholas, 2026-12-12). It lives in `android/` and does what the iOS app does, against the same wire.

- **Package** `com.artifact.facsimile`. Kotlin and Jetpack Compose; the widget is Glance.
- **Rendering** is the same bundled copy of `server/public/`, loaded in an off-screen `WebView` at 384 dots, captured, thresholded and saved as a PNG.
- **The roll, the printing animation, the sounds and setup** are as on iOS. The sounds are the same WAV files from `tools/sounds.py`.
- **The widget** follows the iOS rule: one 384-dot picture, whole device pixels a dot with padding where the widget is wide enough for at least one multiple, scaled down with smoothing where it is narrower, the top of the sheet showing. Its background is transparent, so the wallpaper shows around the print (Nicholas, 2026-12-12); Android has no glass tile.
- **Sharing matches contacts** (Nicholas, 2026-12-12). The app is a share target for text, links and images, and it publishes the recent recipients as sharing shortcuts, so the people last faxed appear in Android's share sheet by name. The compose sheet picks a recipient from the phone's contacts (`READ_CONTACTS`), offers each number of a contact, and still takes a typed number. Contacts stay on the phone.
- **The system contact picker, not `READ_CONTACTS`** (Nicholas, 2026-12-12; supersedes the picker part of the line above). The Android compose sheet opens the system's contact picker for one phone number and holds no contacts permission, so Play needs no Contacts permission declaration. iOS is unchanged.
- **No push.** There is no Firebase project for Facsimile. A fax arrives while the app is open or when WorkManager runs a periodic poll.

## Not verified

- Whether a share extension can read contacts under the access granted to the app, and whether it can show the permission prompt itself.
- Number conversion outside the US and Canada. The first build handles `+1` numbers and numbers already written with a country code.

- Whether WebKit applies an SVG threshold filter from CSS to a whole sheet, and how its dots compare with Chrome's.
- Whether measuring in the page solves a fitted line to the same `wdth` as `tools/fit.py`.
- Everything on the "Not verified" list in the protocol comment on issue #3.
