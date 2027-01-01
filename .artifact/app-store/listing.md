# Facsimile: App Store Connect and TestFlight

Bundle ID `com.artifact.facsimile`. Version 1.0 (`MARKETING_VERSION` in
`ios/project.yml`). iPhone only, portrait, iOS 26 or later. Revised 2026-12-14.
The name and the subtitle are set in App Store Connect; nothing else here has
been entered there.

The copy describes the app as the code describes it at commit 38d3942: `ios/`,
`server/src` and `server/wrangler.jsonc`. Where the site (`site/index.html`,
`site/privacy.html`, `site/support.html`) and the code disagree, the copy
follows the code, and "Where the site is behind the code" below lists each
case. Printer claims follow the site, which is the only record of what has
printed. The app was not run for this revision. Read "Not verified" before
entering anything.

Counts are checked by `uv run python .artifact/src/check_copy.py`.

## Decided

Nicholas, 2026-12-12, unless the row says otherwise.

| What | Value |
|---|---|
| Name and subtitle | `Facsimⅰle - Fax your friends` and `Tiny printed memos`. Set in App Store Connect. Not to change. |
| Privacy Policy URL | https://facsimile.fyi/privacy. Live: answered 200 on 2026-12-12. Not fetched again. |
| Support URL | https://facsimile.fyi/support. Live: 200 on 2026-12-12. |
| Terms | https://facsimile.fyi/terms. Live: 200 on 2026-12-12. Apple's standard licence agreement is assumed for the EULA field. |
| Marketing URL | https://facsimile.fyi. Live: 200 on 2026-12-12. Optional field. |
| TestFlight feedback email | support@artifact.com |
| How App Review signs in | User name `<REVIEW_ADDRESS>`, typed in the FAX NO. field with any name. Password: "No code needed". It signs in at once and three sample faxes print. See `review-notes.md`. |
| Price | Free |

## Needs Nicholas

| What | Value here | Why it is open |
|---|---|---|
| App Review contact: first name, last name, phone | TBD (Nicholas) | Required for Beta App Review and App Review. The email is support@artifact.com. |
| Copyright | TBD (Nicholas) | The privacy page names the publisher Artifact Creative Foundation, which would make the line `2026 Artifact Creative Foundation`; not confirmed. |
| The privacy policy and push | Not updated | `site/privacy.html` does not name Apple's or Google's push services or the push token. App Privacy below declares the token. Reviewers compare the two. |
| The widget's private API | Undecided | `ios/FacsimileWidget/TransparentWidgetBackground.m` uses private WidgetKit API. App Review may reject it. See `review-notes.md`. |
| Blocking and reporting | Not built | Guideline 1.2 asks for both in an app where people send each other content. The support page takes reports by email. |
| Deleting an account | By email only | Guideline 5.1.1(v) asks for deletion to start in the app. https://facsimile.fyi/support#delete tells a person to email support@artifact.com. A person can remove an address under NUMBERS, but not the last one, and nothing in the app or on the server deletes a machine. |
| Privacy policy link in the app | None | Guideline 5.1.1(i). No Swift file in `ios/` contains `/privacy`, `/terms` or `/support`. |
| `PrivacyInfo.xcprivacy` | None | `ios/` has no privacy manifest. |
| Category | Social Networking, then Utilities | A recommendation, not a decision. Play's category is decided as Communication; the App Store has no category of that name. |
| The contacts answer in App Privacy | Declared | A judgement call; see the note under App Privacy. |
| Availability | TBD (Nicholas) | Assumed every territory. |
| iPhone Duo screenshots, header and search images | Not made | Optional. See "Screenshots". |

## Where the site is behind the code

The copy follows the code in each of these. The site needs the same changes.

| The site says | The code says |
|---|---|
| A number is claimed with a code sent by text. | `ENABLE_PHONE` is `"false"` in `server/wrangler.jsonc`. Only an email address can be claimed, and both apps say `EMAIL FOR NOW. PHONE SUPPORT COMING SOON`. |
| It does not send notifications. | An `INCOMING FAX` alert, removed once the fax prints (`ios/Facsimile/Push.swift`, `server/src/push.ts`). |
| Tap the gear, then PRINTER. A phone has one printer at a time. | The gear opens FAX NUMBER, which lists FAX MACHINES with ADD MACHINE. Several printers can be saved; one is the DEFAULT, and others print with ALSO PRINTS FAXES on (`ios/Facsimile/Printer/MachineViews.swift`). |
| There are four forms. | Twelve cover sheets and NONE (`FaxForm` in `ios/Shared/Models.swift`). |
| A fax to a number nobody has claimed is refused (index), or held (privacy). | Held for 99 hours for whoever claims the address (`sendFax` in `server/src/index.ts`, status 202). The privacy page is right. |
| On iPhone it does not print on paper in the background. | `bluetooth-central` and `remote-notification` are in `UIBackgroundModes`, and the code prints on a background connect. Not checked on hardware, so the description promises nothing. |
| Nothing about numbers, e-readers or network printers. | NUMBERS (several addresses and a default), a CrossPoint e-reader, and printers on the network at port 9100. |

## Store listing

### Name — 28 / 30

```
Facsimⅰle - Fax your friends
```

### Subtitle — 18 / 30

```
Tiny printed memos
```

### Promotional text — 160 / 170

```
Your phone says INCOMING FAX. A strip of receipt paper feeds down the screen to the sound of a motor, and out of the receipt printer beside you if you have one.
```

### Description — 3451 / 4000

```
Your phone says INCOMING FAX. You open it, and a strip of receipt paper feeds down the screen one row at a time, to the sound of a motor: URGENT across the top in heavy black, then your name, the sender's, and a line about dinner on Saturday. If a receipt printer is on beside you, the same fax comes out of it on paper, and you tear it off.

Facsimile is a pocket fax machine. You claim a fax number with a six-digit code, and after that anyone on Facsimile can fax you, and you can fax them. For now a fax number is an email address. Phone numbers are not accepted yet.

Every fax is drawn the way a thermal printer draws it: black dots on white paper, 384 dots across. Photos are dithered into dots. Nothing is grey and nothing is in colour.

TO SEND
- Write a message and choose a FORM. There are twelve cover sheets, among them URGENT, ADDRESSED, STAMP, ROUTING SLIP and WHILE YOU WERE OUT. NONE sends the message bare.
- Address it to a contact, or type a fax number.
- Add up to four photos.
- Share text, a link or photos to Facsimile from another app.
- A fax to an address nobody has claimed is held for 99 hours, and prints for whoever claims it in that time.

TO RECEIVE
- A notification says INCOMING FAX. It is removed once the fax has printed.
- Open the app and whatever is waiting prints.
- Prints stay on the roll, on this phone. Scroll back through them. SENT shows what you sent.
- Put the latest fax on your Home Screen with the widget.

NUMBERS
- Add more addresses under NUMBERS, each with a code of its own. A fax to any of them comes out on your phone.
- One is the DEFAULT. Your faxes go out from it.

FAX MACHINES
- With no printer, the phone is the machine. A fax prints down the screen with the handshake, the motor and the cut.
- Three receipt printers have printed so far: the Core Innovations CTP500 on 58mm paper, the NETUM NT-861 on 80mm paper with a cutter, and the Phomemo M02 on 53mm paper.
- From an iPhone, the CTP500 has printed a test sheet. iPhone works with the kinds of CTP500 that use Bluetooth Low Energy. The NT-861 has not been tried from an iPhone yet.
- Tap the gear on the roll, then ADD MACHINE, and pick the printer. PRINT TEST SHEET prints one.
- With the app open and the printer on and near the phone, a fax prints on paper and on the roll.
- If the printer is off, the fax is marked NOT PRINTED on the roll, and prints the next time the printer connects. Hold a fax and choose PRINT to print it again.

WHAT IT DOES NOT DO
- It does not reach real fax machines or the telephone network. A fax goes only to an address someone has claimed in Facsimile.
- It does not print on paper without a phone. The printer has no number of its own and gets its faxes from the app.
- There are no feeds, likes or read receipts.
- You cannot yet block a sender, report a fax or delete your machine in the app. To have your machine and faxes deleted, see facsimile.fyi/support#delete.

PRIVACY
Your contacts are read on your phone to address a fax and are not uploaded. Only the address you choose is sent. The server holds a fax until it has printed on every phone it was sent to, or for 99 hours, then deletes its text, its photos and the record of who sent it to whom. To send the notification, Apple's push service is given a token for your phone and the sender's handle, a ten-character code that stands for their address. Faxes are not encrypted end to end. There are no ads, no analytics and no tracking.
```

### Keywords — 97 / 100

```
facsimile,thermal,receipt,printer,paper,cover sheet,dither,1-bit,pocket,message,retro,widget,note
```

The name and subtitle already carry fax, friends, tiny, printed and memos, so
none of them is repeated. `facsimile` is kept because the name is spelled with
`ⅰ` (U+2170), which search may not read as an `i`.

### URLs

| Field | Value |
|---|---|
| Support URL | https://facsimile.fyi/support |
| Marketing URL | https://facsimile.fyi |
| Privacy Policy URL | https://facsimile.fyi/privacy |

### General

| Field | Value |
|---|---|
| Primary category | Social Networking (recommended) |
| Secondary category | Utilities (recommended) |
| Copyright | TBD (Nicholas) |
| Price | Free |
| Licence agreement | Apple's standard EULA |
| Primary language | English (U.S.) |
| Content Rights | Yes, the app contains third-party content: the typefaces Roboto Flex and Roboto Mono, used under the SIL Open Font License, which allows it. |
| Export compliance | No non-exempt encryption. `ITSAppUsesNonExemptEncryption` is `false` in `ios/Facsimile/Info.plist`; the app uses only the system's HTTPS. |
| Sign-in required | Yes. See `review-notes.md`. |
| Made for Kids | No |

## Age rating

Answered from what a person can make with the app: any text and any photo, sent
to any claimed address, with no filter. Push changes none of these answers: the
alert carries the words INCOMING FAX and the sender's handle, never the fax.

| Question | Answer |
|---|---|
| Messaging and chat | Yes. People send each other faxes. |
| User-generated content | Yes. Text and photos, unfiltered and unmoderated. |
| Advertising | No |
| Parental controls | No |
| Age assurance | No |
| Unrestricted web access | No. A shared link prints as text; the app has no browser. |
| Gambling, contests, loot boxes | No |
| Violence, sexual content or nudity, profanity or crude humour, horror, alcohol, tobacco or drug use, medical information, guns or weapons (in the app's own content) | None |

The rating App Store Connect computes from these has not been seen. Expect it
to be raised by the two "Yes" answers.

## App Privacy

Tracking: **No.** No data is used to track. There is no advertising SDK, no
analytics SDK and no third-party SDK of any kind in `ios/`. Push uses Apple's
own frameworks.

Data collected, all **linked to the person** (each is tied to a machine, which
is tied to an address) and all for **App Functionality** only:

| Apple's data type | What it is here | Rests on |
|---|---|---|
| Contact Info: Email Address | The address claimed as the fax number, and any added under NUMBERS. Sent to the server and kept. The code goes by Cloudflare Email Sending from hello@facsimile.fyi. | `POST /api/v1/verifications`, `POST /api/v1/machines`, `POST /api/v1/account/numbers`; D1 `machines`, `numbers`, `accounts`; `server/src/email.ts`. |
| Contact Info: Phone Number | Not claimable today: `ENABLE_PHONE` is `"false"`, and a claim on a number is refused with `phone-disabled`. Declared because the form still takes a number as a recipient, and because claiming returns when the flag is turned on, with Twilio texting the code. | `phoneEnabled` in `server/src/store.ts`; `server/wrangler.jsonc`. |
| Contact Info: Name | The machine's name, typed at setup. Printed on faxes this person sends. | `POST /api/v1/machines` field `name`; D1 `machines.name`. |
| User Content: Emails or Text Messages | The text of a fax, as HTML. Held until it has printed at every machine it was sent to, and 99 hours at most. | `POST /api/v1/faxes`; R2; `HOLD_MS` in `server/src/store.ts`. |
| User Content: Photos or Videos | Photos in a fax, scaled down on the phone before upload. Held the same way. | `PUT /api/v1/photos/{id}`; R2. |
| Contacts | The addresses a person faxes. One is sent each time, the one chosen; the address book is never uploaded. The server keeps who faxed which address, when, and whether it printed only while the fax is held; the record is deleted with the fax. | `CNContactStore` is read only for the picker (`ios/ShareUI/Contacts.swift`); `to` in `POST /api/v1/faxes`; D1 `faxes` and `transmissions`. |
| Identifiers: User ID | The machine's ID, and a bearer token kept on the phone and stored hashed on the server. The address's handle, ten characters that stand for it in links and in the alert. | D1 `machines.id`, `machines.token_hash`, `handles`; `server/src/handle.ts`. |
| Identifiers: Device ID | **New with push.** The APNs device token of this install, with the APNs environment. Sent once the machine is claimed, whether or not notifications are allowed. Replaced when it changes. Deleted when the phone lets go of the machine, or when APNs reports the token dead. | `PUT` and `DELETE /v1/machines/{id}/push`; D1 `push_tokens`; `ios/Facsimile/Push.swift`; `dropToken` in `server/src/push.ts`. |

Not collected: location, health, financial information, browsing history,
search history, purchases, diagnostics, usage data, an advertising identifier.
The server's logs carry IDs and counts, not addresses, names or content
(`server/src/store.ts`).

Notes on these answers:

- **The device token is declared as Device ID.** Apple's type is "the device's advertising identifier, or other device-level ID". A push token names an install, not a device, which argues against. It is declared because it is kept on the server beyond the request and tied to a machine.
- **What Apple's push service is sent:** the token, the title `INCOMING FAX`, the body `FROM ~HANDLE` (or `NEW FAX`), the fax's ID as the collapse ID, and its reference (`FX-000025`) so the app can remove the alert. No name, address, text or photo. A second, silent push carries nothing but `content-available`.
- **The verification code** is not kept. The server makes it, mails it, and keeps a hash for ten minutes.
- **Contacts is a judgement call.** The address book stays on the phone, which argues for not declaring it. The server's record of who faxed whom, kept while a fax is held, is a social graph, which argues for declaring it. It is declared here because the skill warns against under-declaring.
- **Fax content is declared** although it is deleted once printed, because it is held for longer than the request that carries it.
- **What stays on the phone** and is not collected: the prints, the sent copies, the saved people, the last eight recipients, the saved printers and the machine's token.
- **Who else handles the data:** Cloudflare (the Worker, D1, R2, and Email Sending) and Apple (APNs). Twilio (Verify or Messaging) texts the codes for phone numbers; it is not used while phone numbers are off. Nothing is sold or passed to anyone for their own use.
- **The privacy policy is behind.** `site/privacy.html` says nothing of push, the token or Apple. It needs a line before this label is entered.

## Screenshots

Raw simulator captures, RGB, no alpha, status bar at 9:41, as the skill asks.
No frames and no captions. The same five scenes, in this order, at both sizes.
They were captured on 2026-12-12 and not again for this revision.

| # | File | Scene |
|---|---|---|
| 1 | `01-roll.png` | The roll: an URGENT cover sheet and the fax under it |
| 2 | `02-printing.png` | A photo fax partway out of the slot |
| 3 | `03-photo-fax.png` | The finished photo fax on the roll |
| 4 | `04-compose.png` | The FAX sheet, addressed to MARGOT with the STAMP form |
| 5 | `05-widget.png` | The widget on the Home Screen, on the glass |

| Folder | Size | Simulator | State |
|---|---|---|---|
| `iphone-6.3/` | 1206 x 2622 | iPhone 18 Pro, iOS 27.2 | Done. The required set. |
| `iphone-6.9/` | 1320 x 2868 | iPhone 18 Pro Max, iOS 27.2 | Done. Optional. |
| `iphone-duo-outer/` | 1398 x 2034 | iPhone Duo | Not made. Optional until April 2027. |
| `iphone-duo-inner/` | 2007 x 2853 | iPhone Duo | Not made. Same. |
| Header image | 3840 x 1646 | | Not made. Optional. |
| Search results image | 3:2 | | Not made. Optional; search shows the screenshots instead. |

The setup screen is left out on purpose: it changes with verification.

## TestFlight

### Beta App Description — 539 / 4000

```
Facsimile is a small network of faxes. You claim a fax number with a six-digit code, and anyone else on Facsimile can fax it. For now a fax number is an email address. Each fax is drawn in black dots, 384 across, and prints down the screen on a strip of receipt paper with the sounds of the machine, and on a receipt printer if one is added. Prints stay on a roll on your phone, a notification says INCOMING FAX, and a widget shows the latest print on the Home Screen.

This build is for people who will fax each other and say what breaks.
```

### What to Test, build 1.0 — 2571 / 4000

```
Facsimile 1.0. Your fax number is an email address for now, and faxes print on a roll of paper on the screen and on a receipt printer if you have one.

SETTING UP
- Enter a name and an email address in FAX NO. and tap VERIFY. A six-digit code arrives by email from hello@facsimile.fyi. Enter it and tap CLAIM.
- Try a wrong code. Try one that is more than ten minutes old.
- Type a phone number. You should be told to write an email address.
- Allow notifications when asked.

RECEIVING
- Ask another tester to fax you, once with the app open and once with it closed.
- With the app closed, a notification should say INCOMING FAX. Open the app: the fax prints and the notification goes.
- Watch the print. The paper should feed row by row with the handshake, the motor and the cut, and stop at a torn edge.
- With the phone on silent there should be no sound. With Reduce Motion on, the print should appear without feeding.
- Quit and open the app again: every print should still be on the roll.

SENDING
- Open the FAX sheet, pick a contact or type an address, and swipe through the forms under FORM. Send with several.
- Fax an address nobody has claimed. It should show as WAITING under SENT.
- From Photos, Safari and Notes, share a photo, a link and some text to Facsimile. Try four photos at once.
- Refuse access to contacts, then check that you can still type an address.

NUMBERS
- Tap the gear, then ADD NUMBER, and add a second email address with its code. A fax to either should come out on your phone.
- Make the second the DEFAULT and send a fax. It should be headed with that address.
- REMOVE one. The last one cannot be removed.

FAX MACHINES (if you have a CTP500, an NT-861 or an M02)
- Tap the gear, then ADD MACHINE, pick the printer and tap PRINT TEST SHEET.
- Have a fax sent to you with the app open and the printer on. It should print on paper and on the roll.
- Turn the printer off and have another sent. It should say NOT PRINTED on the roll, and print when the printer connects again.
- Leave the app in the background with the printer on and have a fax sent. Say whether it printed.

WIDGET
- Add the Facsimile widget to the Home Screen at each of its three sizes.

KNOWN IN THIS BUILD
- Phone numbers cannot be claimed yet.
- You cannot block a sender, report a fax or delete your machine in the app.

TELL US ABOUT
- A fax that never arrived, or printed twice.
- A notification that stayed after its fax printed, or never came.
- A print that looks wrong: clipped text, a photo that is all black or all white.
- A code that did not arrive.
```

### Test information

| Field | Value |
|---|---|
| Feedback email | support@artifact.com |
| Marketing URL | https://facsimile.fyi |
| Privacy Policy URL | https://facsimile.fyi/privacy |
| Beta App Review contact | TBD (Nicholas) |
| Sign-in required | Yes. User name `<REVIEW_ADDRESS>`, password "No code needed"; see `review-notes.md`. |
| Review notes | The fenced block in `review-notes.md` |
| Licence agreement | Apple's standard EULA |

An internal TestFlight group needs none of this and no Beta App Review. An
external group needs all of it.

## Not verified

- **The app was not run for this revision.** Every claim is read from the code and the site at commit 38d3942.
- **A notification on a phone.** `docs/plans/2026-12-14-push.md` lists as not verified: the silent push on a real phone, the alert being removed after a print on a device, and token rotation. It also says iOS cannot remove an alert that arrives after the print has finished. The description says the notification is removed once the fax has printed.
- **Whether production has APNs credentials.** The server sends nothing without them. `ios/Facsimile/Facsimile.entitlements` has `aps-environment` `development`; the store build's signing is expected to change it to `production`, and that was not checked.
- **A fax arriving and printing on paper by itself.** The site says it has not been checked on a printer. The description says a fax prints on paper with the app open and the printer on.
- **The Phomemo M02 from an iPhone.** The site says three printers have printed, and names the phone only for the CTP500 and the NT-861. The description does the same.
- **The NT-861 from an iPhone** has not been tried, and the description says so.
- **Printing in the background on iPhone.** The code is there; the site says it does not happen; no one has seen it on hardware. The description leaves it out.
- **Left out of the description on purpose:** the P1 mini thermal printer (nothing has printed on one), printers on the network at port 9100 (no record that one has printed that way), a second printer with ALSO PRINTS FAXES, the CrossPoint e-reader, and links to a person (`facsimile.fyi/to/…`). The review notes tell App Review about the first four.
- **Sample faxes and the review account** are read from `server/src/review.ts` and `server/src/sample-fax.ts`, not tried against production.
- **The 99-hour hold for an unclaimed address** is read from `sendFax` and the privacy page, not tried.
- **The screenshots are from 2026-12-12**, from a Debug build, and show the roll on the screen only. Screenshot 4 shows the compose sheet as it was then.
- **Account deletion is by hand.** No endpoint deletes a machine, and no one has carried out a deletion yet.
- **The URLs** were last fetched on 2026-12-12.
- **The age rating** App Store Connect computes has not been seen.
- **Silent switch and Reduce Motion** are read from the code (`PrinterSounds.swift`, `RollView.swift`) and the site, not tried.
- **Keywords** have not been checked against search volume, and whether search reads `ⅰ` as `i` is not known.
