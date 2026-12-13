# Facsimile: Google Play

Package `com.artifact.facsimile`. Version 0.1. Android 12 (API 31) or later
(`minSdk` in `android/app/build.gradle.kts`). Prepared 2026-12-12. Nothing here
has been entered in Play Console.

The copy describes the app as `android/README.md`, `server/src` and the site
(`site/index.html`) describe it at commit 315bbaf: a number is claimed with a
six-digit code sent to it by text, and a fax prints on a Bluetooth receipt
printer as well as on the roll on the screen. The app was not run. Read "Not
verified" at the end before entering anything.

Counts are checked by `uv run python .artifact/src/check_copy.py` and by the
skill's `validate.py`.

## Decided

Nicholas, 2026-12-12, unless the row says otherwise.

| What | Value |
|---|---|
| Privacy policy URL | https://facsimile.fyi/privacy. Live: answered 200 on 2026-12-12. |
| Website | https://facsimile.fyi. Live: 200. |
| Support page | https://facsimile.fyi/support. Live: 200. |
| Terms | https://facsimile.fyi/terms. Live: 200. |
| Contact email (shown on the listing, required) | support@artifact.com |
| Account deletion URL | https://facsimile.fyi/support#delete. The section tells a person to email support@artifact.com to have their station and faxes deleted. It is live once the server is deployed from this branch's merge; `/support` is live now without the section. Nothing in the app or the server deletes a station: a person does it by hand. |
| How Play's reviewers sign in | App access: "All or some functionality is restricted". User name `arfct.test@gmail.com`, typed in the FAX NO. field with any name. Password: "No code needed". It signs in at once and three sample faxes print (`server/src/review.ts`). |
| Target age | 13 and over |
| Category | Communication |
| Free or paid | Free |

## Needs Nicholas

| What | Value here | Why it is open |
|---|---|---|
| Developer name on the listing | TBD (Nicholas) | Whatever the Play developer account says. |
| Blocking and reporting | Not built | Play's user-generated content policy asks for in-app reporting and blocking. The support page takes reports by email. |
| Screenshots | Not captured | See "Screenshots still needed". |

## App name — 9 / 30

```
Facsimile
```

## Short description — 78 / 80

```
Fax a friend's number. It prints on their receipt printer, or on their screen.
```

## Full description — 2856 / 4000

```
A friend faxes your phone number. The small receipt printer beside you starts, and a strip of paper 58mm wide feeds out: URGENT across the top in heavy black, DO NOT LEAVE IN THE TRAY under it, then your name, the sender's, and a line about dinner on Saturday. You tear it off at the bar.

Facsimile makes your phone number a fax station. You claim the number with a six-digit code sent to it by text. After that, anyone with a station can fax you, and you can fax any number that has been claimed.

Every fax is drawn the way a thermal printer draws it: black dots on white paper, 384 dots across. Photos become dots too. Nothing is grey and nothing is in colour.

THE PRINTER
- Facsimile prints on a Core Innovations CTP500, a Bluetooth thermal receipt printer that takes 58mm paper. Some show up in the Bluetooth list as Stone Printer.
- Attach it in the app under PRINTER and print a test sheet. A phone has one printer at a time.
- With the app open and the printer on and near the phone, each fax you receive prints on paper and on the phone's roll.
- If the printer is off, the fax is marked NOT PRINTED on the roll. It prints the next time the printer connects.
- With no printer, a fax prints down the screen on a strip of paper, one row at a time, with the handshake, the motor and the cut.

TO SEND
- Write a message and choose a FORM: NONE, STANDARD, ADDRESSED or STAMP. The forms are cover sheets, set like the ones office machines used to print.
- Address it to a contact, or type a number.
- Share text or photos from another app. People you faxed lately appear by name in the share sheet.

TO RECEIVE
- Open the app and whatever is waiting prints.
- Prints stay on the roll, on this phone. Scroll back through them.
- Put the latest fax on your home screen with the widget. The wallpaper shows around the paper.

WHAT IT DOES NOT DO
- It does not reach real fax machines or the telephone network. A fax goes only to a number someone has claimed in Facsimile.
- It does not send notifications. A fax that arrives while the app is closed is on the roll when you open it.
- It does not print on paper without a phone. The printer has no number of its own and gets its faxes from the app over Bluetooth.
- There are no feeds, likes or read receipts.
- You cannot yet block a sender or delete your station in the app. To have your station and faxes deleted, see facsimile.fyi/support#delete.

PRIVACY
The app does not read your address book. To address a fax, type a number or pick one from the phone's own contact picker, which gives the app that one contact. Only the number you choose is sent. The server holds a fax until it has printed on every phone it was sent to, or for 99 hours, then deletes its text, its photos and the record of who sent it to whom. Faxes are not encrypted end to end. There are no ads, no analytics and no tracking.
```

## Release notes, first testing build (en-US) — 431 / 500

```
The first build of Facsimile.

- Claim your phone number as a station with a code sent by text.
- Fax any claimed number, from the app or from the share sheet.
- Faxes print on the roll with sound, and stay there.
- Attach a Core Innovations CTP500 receipt printer and faxes print on paper too.
- A widget shows the latest fax on the home screen.

Not in this build: notifications, blocking a sender, deleting a station in the app.
```

Internal testing needs no notes; closed and open testing do.

## Graphics

| File | Size | State |
|---|---|---|
| `icon-512.png` | 512 x 512, RGB | Done. The app icon, the FACSIMILE wordmark in black on white. |
| `feature-graphic-1024x500.png` | 1024 x 500, RGB | Done. The wordmark over `YOUR PHONE NUMBER TAKES FAXES` in Roboto Mono. |

Both are drawn by `.artifact/src/make_art.py`.

## Screenshots still needed

None were captured: the emulator was in use. Files go flat in this folder,
24-bit PNG with no alpha, between 16:9 and 9:16.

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
| App access | Restricted: a claimed number is needed. Reviewers use `arfct.test@gmail.com` in the FAX NO. field, any name, no code. |
| Target audience | 13 and over |
| Tags | TBD in Console; fax and messaging if offered |

## Content rating questionnaire

| Question | Answer |
|---|---|
| Category | Social networking or communication |
| Violence, sexuality, language, controlled substances, gambling in the app's own content | No |
| Can users interact or exchange content? | Yes. Text and photos, between any two stations. |
| Is that content moderated or filtered? | No |
| Can users block or report? | No |
| Shares the user's location with others | No |
| Digital purchases | No |

## Data safety

**Does the app collect or share any of the required user data types?** Yes.
**Is all of it encrypted in transit?** Yes: HTTPS to the server, and from the
server to Twilio and Cloudflare.
**Can users ask for their data to be deleted?** Yes, by email:
https://facsimile.fyi/support#delete. Nothing in the app does it.

Nothing is **shared** in Play's sense. Twilio and Cloudflare handle data for
Facsimile as service providers, which Play does not count as sharing. A fax a
person sends to another person is their own action, which Play also does not
count.

Collected, each for **App functionality** only, and each **required** except
where noted:

| Play's data type | What it is here | Rests on |
|---|---|---|
| Personal info: Phone number | The number claimed as the station. Kept by the server; sent to Twilio Verify to text the code and check it. | `POST /api/v1/verifications`, `POST /api/v1/stations`; D1 `stations`, `numbers`. |
| Personal info: Name | The station's name, typed at setup, printed on faxes this person sends. | `POST /api/v1/stations` field `name`. |
| Personal info: Email address | Optional. Only if a person claims an email address in place of a number; the code goes by Cloudflare Email Sending from hello@facsimile.fyi. | The plan's "Email addresses". |
| Personal info: User IDs | The station's ID and its bearer token (hashed on the server). | D1 `stations.id`, `stations.token_hash`. |
| Messages: Other in-app messages | The text of a fax. Held until printed at every station it was sent to, and 99 hours at most (`HOLD_MS` in `server/src/store.ts`). | `POST /api/v1/faxes`; R2. |
| Photos and videos: Photos | Photos in a fax, scaled to 576 px wide before upload. Held the same way. Optional. | `PUT /api/v1/photos/{id}`; R2. |
| Contacts | The numbers a person faxes: one number each time, typed or chosen in the system contact picker. The address book is not read or uploaded. The server keeps who faxed which number and when only while the fax is held; the record is deleted with the fax. | `ACTION_PICK` on `Phone.CONTENT_URI` (no `READ_CONTACTS`); `to` in `POST /api/v1/faxes`; D1 `transmissions`; `server/migrations/0004_delete_fax_records.sql`. |

Not collected: location, financial info, health, web browsing, app activity,
app info and performance (no crash or diagnostics SDK), device or other IDs,
files and documents, calendar, audio.

Is the data processed ephemerally? No for all of the above; even fax content is
stored until it prints.

From version code 3 the app holds no contacts permission.
A recipient is typed, or picked through the system's contact picker
(`ACTION_PICK` on `Phone.CONTENT_URI`), which grants read access to the one
row chosen and nothing else. The number a fax is addressed to still goes to
the server as `to` in `POST /api/v1/faxes` and is kept in D1 `transmissions`
while the fax is held; so Contacts stays in the data safety form. The picked name stays on the phone with the recent
recipients.

Permissions in the release manifest (version code 3, read back with `aapt2
dump badging`): `INTERNET`, `BLUETOOTH_SCAN` (`neverForLocation`),
`BLUETOOTH_CONNECT`, `BLUETOOTH` and `BLUETOOTH_ADMIN` (max SDK 30),
`WAKE_LOCK`, `ACCESS_NETWORK_STATE`, `RECEIVE_BOOT_COMPLETED`,
`FOREGROUND_SERVICE` (the last four from WorkManager), and the app's own
`DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION`. No `READ_CONTACTS`, so there is no
Contacts permission declaration in Console.

## Not verified

- **The Android app was not run for this listing**, except the contact picker, checked on an emulator in #35.
- **A fax arriving and printing on paper by itself.** A CTP500 has printed a test sheet from an iPhone and from an Android phone; a fax arriving and printing by itself has not been checked on a printer.
- **Account deletion is by hand.** No endpoint deletes a station, and no one has carried out a deletion yet.
- **Forms.** The iOS listing names the cover-sheet forms. This one does not, because `android/README.md` does not say the Android compose sheet has them.
- **Verification is described from the plan, not from code.**
- **The data safety answers for Twilio and for email** rest on the plan alone.
- **The manifest's permissions** were read back from the version code 3 release APK. Check them again if a later build adds any.
- **The icon after Play's mask.** `icon-512.png` is the wordmark across 84% of the width. Play rounds the corners; the wordmark should clear them, but it has not been seen in Console.
- **The name.** "Facsimile" may be taken on Play. Not checked.
