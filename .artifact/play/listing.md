# Facsimile: Google Play

Package `com.artifact.facsimile`. Version 1.0 (`versionName` is read from
`MARKETING_VERSION` in `ios/project.yml`). Android 12 (API 31) or later
(`minSdk` in `android/app/build.gradle.kts`). Revised 2026-12-14. Nothing here
has been entered in Play Console; the full description that is live there is
the one from 2026-12-12, which this replaces.

The copy describes the app as the code describes it at commit 38d3942:
`android/`, `server/src` and `server/wrangler.jsonc`. Where the site
(`site/index.html`, `site/privacy.html`, `site/support.html`) and the code
disagree, the copy follows the code; `../app-store/listing.md` lists each case
under "Where the site is behind the code". Printer claims follow the site,
which is the only record of what has printed. The app was not run for this
revision. Read "Not verified" at the end before entering anything.

Counts are checked by `uv run python .artifact/src/check_copy.py`.

## Decided

Nicholas, 2026-12-12, unless the row says otherwise.

| What | Value |
|---|---|
| Privacy policy URL | https://facsimile.fyi/privacy. Live: answered 200 on 2026-12-12. Not fetched again. |
| Website | https://facsimile.fyi. Live: 200 on 2026-12-12. |
| Support page | https://facsimile.fyi/support. Live: 200 on 2026-12-12. |
| Terms | https://facsimile.fyi/terms. Live: 200 on 2026-12-12. |
| Contact email (shown on the listing, required) | support@artifact.com |
| Account deletion URL | https://facsimile.fyi/support#delete. The section tells a person to email support@artifact.com to have their machine and faxes deleted. Nothing in the app or the server deletes a machine: a person does it by hand. |
| How Play's reviewers sign in | App access: "All or some functionality is restricted". User name `<REVIEW_ADDRESS>`, typed in the FAX NO. field with any name. Password: "No code needed". It signs in at once and three sample faxes print (`server/src/review.ts`). |
| Target age | 13 and over |
| Category | Communication |
| Free or paid | Free |

## Needs Nicholas

| What | Value here | Why it is open |
|---|---|---|
| Developer name on the listing | TBD (Nicholas) | Whatever the Play developer account says. |
| The privacy policy and push | Not updated | `site/privacy.html` does not name Firebase Cloud Messaging or the push token. Data safety below declares the token. |
| Foreground service declaration | Not filed | The manifest holds `FOREGROUND_SERVICE_CONNECTED_DEVICE` for `PrintService`. Play Console asks what each foreground service type is for, with a video. |
| The feature graphic | Says `YOUR PHONE NUMBER TAKES FAXES` | A phone number cannot be claimed while `ENABLE_PHONE` is `"false"`. The graphic was not redrawn. |
| Blocking and reporting | Not built | Play's user-generated content policy asks for in-app reporting and blocking. The support page takes reports by email. |
| Screenshots | Not captured | See "Screenshots still needed". |

## App name — 9 / 30

```
Facsimile
```

## Short description — 74 / 80

```
A pocket fax machine. Faxes print on your screen, or on a receipt printer.
```

## Full description — 3424 / 4000

```
A friend sends you a fax. The small receipt printer beside you starts, and a strip of paper feeds out: URGENT across the top in heavy black, then your name, the sender's, and a line about dinner on Saturday. You tear it off. With no printer, the same strip feeds down your screen one row at a time, to the sound of a motor.

Facsimile is a pocket fax machine. You claim a fax number with a six-digit code, and after that anyone on Facsimile can fax you, and you can fax them. For now a fax number is an email address. Phone numbers are not accepted yet.

Every fax is drawn the way a thermal printer draws it: black dots on white paper, 384 dots across. Photos are dithered into dots. Nothing is grey and nothing is in colour.

TO SEND
- Write a message and choose a FORM. There are twelve cover sheets, among them URGENT, ADDRESSED, STAMP, ROUTING SLIP and WHILE YOU WERE OUT. NONE sends the message bare.
- Type a fax number, or pick a person you have saved or faxed lately.
- Add up to four photos.
- Share text or photos to Facsimile from another app.
- A fax to an address nobody has claimed is held for 99 hours, and prints for whoever claims it in that time.

TO RECEIVE
- If a fax comes while the app is closed, a notification says INCOMING FAX. It is removed once the fax has printed.
- Open the app and whatever is waiting prints.
- Prints stay on the roll, on this phone. Scroll back through them. SENT shows what you sent.
- Put the latest fax on your home screen with the widget. The wallpaper shows around the paper.

NUMBERS
- Add more addresses under NUMBERS, each with a code of its own. A fax to any of them comes out on your phone.
- One is the DEFAULT. Your faxes go out from it.

FAX MACHINES
- With no printer, the phone is the machine. A fax prints down the screen with the handshake, the motor and the cut.
- Three receipt printers have printed so far: the Core Innovations CTP500 on 58mm paper, the NETUM NT-861 on 80mm paper with a cutter, and the Phomemo M02 on 53mm paper.
- From an Android phone, the CTP500 has printed a test sheet and the NT-861 has printed.
- Tap the gear on the roll, then ADD MACHINE, and pick the printer. PRINT TEST SHEET prints one.
- With the app open and the printer on and near the phone, a fax prints on paper and on the roll.
- If the printer is off, the fax is marked NOT PRINTED on the roll, and prints the next time the printer connects. Hold a fax and choose PRINT to print it again.

WHAT IT DOES NOT DO
- It does not reach real fax machines or the telephone network. A fax goes only to an address someone has claimed in Facsimile.
- It does not print on paper without a phone. The printer has no number of its own and gets its faxes from the app.
- There are no feeds, likes or read receipts.
- You cannot yet block a sender, report a fax or delete your machine in the app. To have your machine and faxes deleted, see facsimile.fyi/support#delete.

PRIVACY
The app does not read your address book. Only the address a fax is sent to goes to the server. The server holds a fax until it has printed on every phone it was sent to, or for 99 hours, then deletes its text, its photos and the record of who sent it to whom. To wake the app when a fax comes, Google's Firebase Cloud Messaging is given a token for this install. The message it carries says only that a fax is waiting. Faxes are not encrypted end to end. There are no ads, no analytics and no tracking.
```

The description leaves out CHOOSE A CONTACT. The system's contact picker hands
back a phone number (`ACTION_PICK` on `Phone.CONTENT_URI`), and no phone number
can be claimed while `ENABLE_PHONE` is `"false"`.

## Release notes, 1.0 (en-US) — 402 / 500

```
Facsimile 1.0.

- A notification says INCOMING FAX when a fax comes while the app is closed.
- NUMBERS: add more addresses, and choose the DEFAULT your faxes go out from.
- FAX MACHINES: the CTP500, the NT-861 and the M02 receipt printers.
- Twelve cover sheets under FORM.
- A fax number is an email address for now.

Not in this build: phone numbers, blocking a sender, deleting a machine in the app.
```

Internal testing needs no notes; closed and open testing do.

## Graphics

| File | Size | State |
|---|---|---|
| `icon-512.png` | 512 x 512, RGB | Done. The app icon, the FACSIMILE wordmark in black on white. |
| `feature-graphic-1024x500.png` | 1024 x 500, RGB | Stale. The wordmark over `YOUR PHONE NUMBER TAKES FAXES` in Roboto Mono; see "Needs Nicholas". |

Both are drawn by `.artifact/src/make_art.py`.

## Screenshots still needed

None were captured. Files go flat in this folder, 24-bit PNG with no alpha,
between 16:9 and 9:16.

| Files | How many | Size |
|---|---|---|
| `phone-1-*.png` onward | 2 at least, 8 at most; 4 or more for promotion | Each side 320 to 3840 px, and 1080 px or more on each side to count for promotion. 1080 x 1920 or larger, portrait. |
| `tablet7-1-*.png` onward | 1 at least, 8 at most. Required by Play. | Each side 320 to 3840 px |
| `tablet10-1-*.png` onward | 1 at least, 8 at most. Required by Play. | Each side 1080 to 7680 px |
| `chromebook-*.png` | Optional; 4 to 8 if any | Each side 1080 to 7680 px |

The scenes to match the App Store set: the roll, a fax partway out of the slot,
the finished photo fax, the compose sheet filled in, the widget on the home
screen. Leave setup out; it changes with verification.

## Store settings

| Field | Value |
|---|---|
| App or game | App |
| Category | Communication |
| Free or paid | Free |
| Contains ads | No |
| App access | Restricted: a claimed address is needed. Reviewers use `<REVIEW_ADDRESS>` in the FAX NO. field, any name, no code. |
| Target audience | 13 and over |
| Tags | TBD in Console; fax and messaging if offered |

## Content rating questionnaire

Push changes none of these answers.

| Question | Answer |
|---|---|
| Category | Social networking or communication |
| Violence, sexuality, language, controlled substances, gambling in the app's own content | No |
| Can users interact or exchange content? | Yes. Text and photos, between any two machines. |
| Is that content moderated or filtered? | No |
| Can users block or report? | No |
| Shares the user's location with others | No |
| Digital purchases | No |

## Data safety

**Does the app collect or share any of the required user data types?** Yes.
**Is all of it encrypted in transit?** Yes: HTTPS to the server, and from the
server to Cloudflare and Google.
**Can users ask for their data to be deleted?** Yes, by email:
https://facsimile.fyi/support#delete. Nothing in the app does it.

Nothing is **shared** in Play's sense. Cloudflare and Google's Firebase Cloud
Messaging handle data for Facsimile as service providers, which Play does not
count as sharing. A fax a person sends to another person is their own action,
which Play also does not count.

Collected, each for **App functionality** only, and each **required** except
where noted:

| Play's data type | What it is here | Rests on |
|---|---|---|
| Personal info: Email address | The address claimed as the fax number, and any added under NUMBERS. Kept by the server. The code goes by Cloudflare Email Sending from hello@facsimile.fyi. | `POST /api/v1/verifications`, `POST /api/v1/machines`, `POST /api/v1/account/numbers`; D1 `machines`, `numbers`, `accounts`; `server/src/email.ts`. |
| Personal info: Phone number | Optional. Not claimable today: `ENABLE_PHONE` is `"false"`. Declared because CHOOSE A CONTACT and the TO field still take a phone number as a recipient, and because claiming returns when the flag is turned on, with Twilio texting the code. | `phoneEnabled` in `server/src/store.ts`; `ContactsSource.kt`. |
| Personal info: Name | The machine's name, typed at setup, printed on faxes this person sends. | `POST /api/v1/machines` field `name`. |
| Personal info: User IDs | The machine's ID and its bearer token (hashed on the server). The address's handle, ten characters that stand for it. | D1 `machines.id`, `machines.token_hash`, `handles`. |
| Messages: Other in-app messages | The text of a fax. Held until printed at every machine it was sent to, and 99 hours at most (`HOLD_MS` in `server/src/store.ts`). | `POST /api/v1/faxes`; R2. |
| Photos and videos: Photos | Photos in a fax, scaled down on the phone before upload. Held the same way. Optional. | `PUT /api/v1/photos/{id}`; R2. |
| Contacts | The addresses a person faxes: one each time, typed or chosen in the system contact picker. The address book is not read or uploaded. The server keeps who faxed which address and when only while the fax is held; the record is deleted with the fax. | `ACTION_PICK` on `Phone.CONTENT_URI` (no `READ_CONTACTS`); `to` in `POST /api/v1/faxes`; D1 `transmissions`. |
| Device or other IDs | **New with push.** This install's Firebase Cloud Messaging registration token. Sent at launch once the machine is claimed, whether or not notifications are allowed. Replaced when it changes. Deleted when the phone lets go of the machine, or when FCM reports the token unregistered. | `PUT` and `DELETE /v1/machines/{id}/push`; D1 `push_tokens`; `Push.kt`; `server/src/push.ts`. |

Not collected: location, financial info, health, web browsing, app activity,
app info and performance (no crash or diagnostics SDK), files and documents,
calendar, audio.

Is the data processed ephemerally? No for all of the above; even fax content is
stored until it prints.

Notes on these answers:

- **What Firebase Cloud Messaging is sent:** the token and a data message, `{ "kind": "fax" }`. No sender, address, text or photo. The app then fetches the fax from our server and posts the notification itself: `INCOMING FAX`, with the sender's name, their number, or a count.
- **The Firebase SDK.** The app links `firebase-messaging` and nothing else from Firebase (`android/gradle/libs.versions.toml`): no Analytics, no Crashlytics. Google's own data disclosure for the messaging SDK, which names the Firebase installation ID, was not read against these answers.
- **The privacy policy is behind.** `site/privacy.html` names Cloudflare and Twilio and says nothing of push, the token or Google.

The app holds no contacts permission. A recipient is typed, or picked through
the system's contact picker, which grants read access to the one row chosen and
nothing else. The picked name stays on the phone with the recent recipients.

Permissions in `android/app/src/main/AndroidManifest.xml` at 38d3942:
`INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_LOCAL_NETWORK` (network printers at
port 9100), `BLUETOOTH_SCAN` (`neverForLocation`), `BLUETOOTH_CONNECT`,
`BLUETOOTH` and `BLUETOOTH_ADMIN` (max SDK 30),
`REQUEST_OBSERVE_COMPANION_DEVICE_PRESENCE`,
`REQUEST_COMPANION_START_FOREGROUND_SERVICES_FROM_BACKGROUND`,
`FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_CONNECTED_DEVICE` and
`POST_NOTIFICATIONS`. WorkManager and Firebase add their own when the manifests
merge. This list is read from the source manifest, not from a release APK. No
`READ_CONTACTS`, so there is no Contacts permission declaration in Console.

## Not verified

- **The Android app was not run for this revision.** Every claim is read from the code and the site at commit 38d3942.
- **A notification on a phone.** Read from `Push.kt` and `android/README.md`. `docs/plans/2026-12-14-push.md` lists what was not verified on a device. Whether the deployed server holds `FCM_SERVICE_ACCOUNT` was not checked; without it nothing is pushed, and a closed app learns of a fax only when its 15-minute job polls.
- **"Removed once the fax has printed."** With no printer added, the code keeps the notification until it is tapped or the app prints the fax on the roll; the second was not traced to the end.
- **A fax arriving and printing on paper by itself.** The site says it has not been checked on a printer. The description says a fax prints on paper with the app open and the printer on.
- **The Phomemo M02 from an Android phone.** The site says three printers have printed, and names the phone only for the CTP500 and the NT-861. The description does the same.
- **Left out of the description on purpose:** TURN ON BACKGROUND PRINTING (a fax printing with the app closed; not checked on hardware), the P1 mini thermal printer (nothing has printed on one), printers on the network at port 9100, a second printer with ALSO PRINTS FAXES, the CrossPoint e-reader, links to a person (`facsimile.fyi/to/…`), and CHOOSE A CONTACT.
- **Sharing a link.** The manifest takes `text/plain` and images. A link shared as text should arrive as text; not tried, so the description says "text or photos".
- **Sample faxes and the review account** are read from `server/src/review.ts` and `server/src/sample-fax.ts`, not tried against production.
- **The 99-hour hold for an unclaimed address** is read from `sendFax` and the privacy page, not tried.
- **Account deletion is by hand.** No endpoint deletes a machine, and no one has carried out a deletion yet.
- **The manifest's permissions** were not read back from a release APK.
- **The URLs** were last fetched on 2026-12-12.
- **The icon after Play's mask.** `icon-512.png` is the wordmark across 84% of the width. Play rounds the corners; the wordmark should clear them, but it has not been seen in Console.
- **The name.** "Facsimile" may be taken on Play. Not checked.
