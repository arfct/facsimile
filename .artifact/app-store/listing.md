# Facsimile: App Store Connect and TestFlight

Bundle ID `com.artifact.facsimile`. Version 0.1. iPhone only, portrait, iOS 26
or later. Prepared 2026-12-12. Nothing here has been entered in App Store
Connect.

The copy and the answers describe the build **with** verification: a number is
claimed with a six-digit code sent to it by text (the plan's "Accounts"
section). When this was written the plan had that design and `ios/` and
`server/` did not yet have the code. Read "Not verified" at the end before
entering anything.

Counts are checked by `uv run python .artifact/src/check_copy.py`.

## Needs Nicholas

| What | Value here | Why it is open |
|---|---|---|
| Privacy Policy URL | https://facsimile.fyi/privacy | NOT YET LIVE. The path the Primer prescribes. The page has to exist before external TestFlight or review. |
| Support URL | https://facsimile.fyi/support | NOT YET LIVE. |
| Terms | https://facsimile.fyi/terms | NOT YET LIVE. The Primer asks for it when a product has accounts and people's own content. Apple's standard licence agreement is assumed for the EULA field. |
| Marketing URL | https://facsimile.fyi | NOT YET LIVE. Optional field. |
| TestFlight feedback email | TBD (Nicholas) | The Primer's usual contact is support@artifact.com; not confirmed for this product. |
| App Review contact: first name, last name, phone, email | TBD (Nicholas) | Required for Beta App Review and App Review. |
| Copyright | TBD (Nicholas) | The Primer names the legal entity Artifact Creative Foundation, which would make the line `2026 Artifact Creative Foundation`; not confirmed. |
| How App Review signs in | Undecided | The app does nothing until a number is claimed with a texted code. Review needs a demo number with a fixed code, or another path. See `review-notes.md`. |
| The widget's private API | Undecided | `ios/FacsimileWidget/TransparentWidgetBackground.m` uses private WidgetKit API. App Review may reject it. See `review-notes.md`. |
| Blocking and reporting | Not built | Guideline 1.2 asks for both in an app where people send each other content. The plan says mute and block are not designed. |
| Deleting an account | Not built | Guideline 5.1.1(v) asks for it in the app. There is no way to release a number or delete a station, in the app or on the server. |
| Privacy policy link in the app | Not built | Guideline 5.1.1(i). No screen in `ios/` links to it. |
| `PrivacyInfo.xcprivacy` | Missing | `ios/` has no privacy manifest. The skill says to mirror the privacy answers in it. |
| Category | Social Networking, then Utilities | A recommendation, not a decision. |
| The contacts answer in App Privacy | Declared | A judgement call; see the note under App Privacy. |
| Price and availability | TBD (Nicholas) | Assumed free, every territory. |
| iPhone Duo screenshots, header and search images | Not made | Optional. See "Screenshots". |

## Store listing

### Name — 9 / 30

```
Facsimile
```

### Subtitle — 29 / 30

```
Your phone number takes faxes
```

### Promotional text — 167 / 170

```
Claim your phone number as a fax station. Anyone with a station can fax it, and each fax prints down the screen on a strip of receipt paper, to the sound of the motor.
```

### Description — 1865 / 4000

```
A fax arrives. The line picks up, the motor starts, and a strip of paper feeds down the screen one row at a time: URGENT across the top in heavy black, DO NOT LEAVE IN THE TRAY under it, then your name, the sender's, and a line about dinner on Saturday. The cutter drops. The print stays on the roll, torn edge and all.

Facsimile makes your phone number a fax station. You claim the number with a six-digit code sent to it by text. After that, anyone with a station can fax you, and you can fax any number that has been claimed.

Every fax is drawn the way a thermal printer draws it: black dots on white paper, 384 dots across. Photos are dithered into dots. Nothing is grey and nothing is in colour.

TO SEND
- Write a message and choose a FORM: NONE, STANDARD, ADDRESSED or STAMP. The forms are cover sheets, set like the ones office machines used to print.
- Address it to a contact or type a number.
- Share text, a link or up to four photos from another app.

TO RECEIVE
- Open the app and whatever is waiting prints, with the handshake, the motor and the cut.
- Prints stay on the roll, on this phone. Scroll back through them.
- Put the latest fax on your Home Screen with the widget.

WHAT IT DOES NOT DO
- It does not reach real fax machines or the telephone network. A fax goes only to a number someone has claimed in Facsimile.
- It does not send notifications. A fax that arrives while the app is closed prints when you open it.
- It does not print on paper. The roll is on the screen.
- There are no feeds, likes or read receipts.

PRIVACY
Your contacts are read on your phone to address a fax and are not uploaded. Only the number you choose is sent. The server holds a fax until it has printed at every station it was sent to, then deletes its contents, and keeps a record of who faxed whom and when. There are no ads, no analytics and no tracking.
```

### Keywords — 99 / 100

```
fax,thermal,receipt,printer,paper,cover sheet,dither,1-bit,station,message,retro,widget,photo,print
```

### URLs

| Field | Value |
|---|---|
| Support URL | https://facsimile.fyi/support (NOT YET LIVE) |
| Marketing URL | https://facsimile.fyi (NOT YET LIVE) |
| Privacy Policy URL | https://facsimile.fyi/privacy (NOT YET LIVE) |

### General

| Field | Value |
|---|---|
| Primary category | Social Networking (recommended) |
| Secondary category | Utilities (recommended) |
| Copyright | TBD (Nicholas) |
| Price | Free (assumed), TBD (Nicholas) |
| Licence agreement | Apple's standard EULA |
| Primary language | English (U.S.) |
| Content Rights | Yes, the app contains third-party content: the typefaces Roboto Flex and Roboto Mono, used under the SIL Open Font License, which allows it. |
| Export compliance | No non-exempt encryption. `ITSAppUsesNonExemptEncryption` is `false` in `ios/Facsimile/Info.plist`; the app uses only the system's HTTPS. |
| Sign-in required | Yes. See `review-notes.md`. |
| Made for Kids | No |

## Age rating

Answered from what a person can make with the app: any text and any photo, sent
to any claimed number, with no filter.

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
analytics SDK and no third-party SDK of any kind in `ios/`.

Data collected, all **linked to the person** (each is tied to a station, which
is tied to a phone number) and all for **App Functionality** only:

| Apple's data type | What it is here | Rests on |
|---|---|---|
| Contact Info: Phone Number | The number claimed as the station. Sent to the server and kept. Sent to Twilio Verify, which texts the code and checks it. | `POST /api/v1/verifications` and `POST /api/v1/stations` in the plan's "Accounts"; D1 tables `stations` and `numbers`. |
| Contact Info: Name | The station's name, typed at setup. Printed on faxes this person sends. | `POST /api/v1/stations` field `name`; D1 `stations.name`. |
| Contact Info: Email Address | Only if a person claims an email address in place of a number. The code goes by Cloudflare Email Sending from hello@facsimile.fyi. | The plan's "Email addresses". |
| User Content: Emails or Text Messages | The text of a fax, as HTML. Held until it has printed at every station it was sent to or has failed three times, and three days at most. | `POST /api/v1/faxes`; R2 `faxes/<id>.html`; deleted when every transmission is finished; R2 lifecycle rule. |
| User Content: Photos or Videos | Photos in a fax, scaled to 576 pixels wide on the phone before upload. Held the same way. | `PUT /api/v1/photos/{id}`; R2. |
| Contacts | The numbers a person faxes. One number is sent each time, the one chosen; the address book is never uploaded. The server keeps who faxed which number, when, and whether it printed, with no expiry. | `CNContactStore` is read only in the picker (`ios/ShareUI/RecipientPicker.swift`); `to` in `POST /api/v1/faxes`; D1 `faxes` and `transmissions`. |
| Identifiers: User ID | The station's ID, and a bearer token kept on the phone and stored hashed on the server. | D1 `stations.id`, `stations.token_hash`; `station.json` in the app group container. |

Not collected: location, health, financial information, browsing history,
search history, purchases, diagnostics, usage data, device or advertising
identifiers. The server's logs carry IDs and counts, not numbers, names or
content (`server/src/store.ts`).

Notes on these answers:

- **The verification code** is not kept. For a phone number Twilio holds it and the server asks Twilio whether it is right. For an email address the server makes the code and keeps a hash for ten minutes.
- **Contacts is a judgement call.** Apple's type is "a list of contacts in the user's phone, address book, or social graph". The address book stays on the phone, which argues for not declaring it. The server's record of who faxed whom is a social graph, which argues for declaring it. It is declared here because the skill warns against under-declaring.
- **Fax content is declared** although it is deleted once printed, because it is held for longer than the request that carries it.
- **What stays on the phone** and is not collected: the prints (PNG files), the last eight recipients, and the station's token, all in the app group container.
- **Who else handles the data:** Cloudflare (the Worker, D1, R2, and Email Sending) and Twilio (Verify). Both act for Facsimile. Nothing is sold or passed to anyone for their own use.

## Screenshots

Raw simulator captures, RGB, no alpha, status bar at 9:41, as the skill asks.
No frames and no captions. The same five scenes, in this order, at both sizes:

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
| `iphone-duo-outer/` | 1398 x 2034 | iPhone Duo | Not made. Optional until April 2027. The simulator was in use by someone else. |
| `iphone-duo-inner/` | 2007 x 2853 | iPhone Duo | Not made. Same reason. |
| Header image | 3840 x 1646 | | Not made. Optional. |
| Search results image | 3:2 | | Not made. Optional; search shows the screenshots instead. |

The setup screen is left out on purpose: it changes with verification.

## TestFlight

### Beta App Description — 465 / 4000

```
Facsimile is a small network of faxes. You claim your phone number as a station with a code sent to it by text, and anyone else with a station can fax it. Each fax is drawn in black dots, 384 across, and prints down the screen on a strip of receipt paper with the sounds of the machine. Prints stay on a roll on your phone, and a widget shows the latest one on the Home Screen.

This is the first build. It is for people who will fax each other and say what breaks.
```

### What to Test, build 0.1 — 1892 / 4000

```
Facsimile 0.1 is the first build. Your phone number becomes a fax station, and faxes print on a roll of paper on the screen.

SETTING UP
- Enter a name and your phone number. A six-digit code arrives by text. Enter it to claim the number.
- Try a wrong code. Try one that is more than a few minutes old.
- If you have a second iPhone, claim the same number on it with a new code. A fax to that number should print on both.

RECEIVING
- Ask another tester to fax your number, once with the app open and once with it closed.
- Watch the print. The paper should feed row by row with the handshake, the motor and the cut, and stop at a torn edge.
- With the phone on silent there should be no sound. With Reduce Motion on, the print should appear without feeding.
- After several faxes, scroll back up the roll. Quit and open the app again: every print should still be there.

SENDING
- Open the FAX sheet, pick a contact or type a number, and send once with each FORM: NONE, STANDARD, ADDRESSED, STAMP.
- Fax a number nobody has claimed. You should be told that no station has claimed it.
- From Photos, Safari and Notes, share a photo, a link and some text to Facsimile. Try four photos at once.
- Refuse access to contacts, then check that you can still type a number.

WIDGET
- Add the Facsimile widget to the Home Screen at each of its three sizes. It should show the latest fax on the glass, with the wallpaper around the paper.

KNOWN IN THIS BUILD
- There are no notifications. A fax that arrives while the app is closed prints when you next open it.
- You cannot block a sender, report a fax, release your number or delete a print.
- It prints on the screen only.

PLEASE TELL US ABOUT
- A fax that never arrived, or printed twice.
- A print that looks wrong: clipped text, a photo that is all black or all white.
- Sound that is out of step with the paper.
- A code that did not arrive.
```

### Test information

| Field | Value |
|---|---|
| Feedback email | TBD (Nicholas) |
| Marketing URL | https://facsimile.fyi (NOT YET LIVE) |
| Privacy Policy URL | https://facsimile.fyi/privacy (NOT YET LIVE) |
| Beta App Review contact | TBD (Nicholas) |
| Sign-in required | Yes. Demo number undecided; see `review-notes.md`. |
| Review notes | The fenced block in `review-notes.md` |
| Licence agreement | Apple's standard EULA |

An internal TestFlight group needs none of this and no Beta App Review. An
external group needs all of it.

## Not verified

- **Verification is described from the plan, not from code.** The setup steps, the error for a wrong code and the second phone on one number are from the plan's "Accounts". The app in the screenshots was built before that code existed.
- **The privacy answers for Twilio and for email** rest on the plan alone. Check them against `server/` when the code lands.
- **The age rating** App Store Connect computes has not been seen.
- **Screenshots are from a Debug build** on the simulator, because the fixtures and the hooks that stage the scenes exist only in Debug. The skill asks for a release build.
- **Silent switch and Reduce Motion** in What to Test are read from the code (`PrinterSounds.swift`, `RollView.swift`), not tried.
- **Background refresh** was not seen to run, so the copy says a fax prints when the app is opened.
- **Keywords** have not been checked against search volume.
