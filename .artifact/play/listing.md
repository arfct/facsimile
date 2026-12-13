# Facsimile: Google Play

Package `com.artifact.facsimile`. Version 0.1. Android 10 (API 29) or later.
Prepared 2026-12-12. Nothing here has been entered in Play Console.

The copy and the answers describe the build **with** verification: a number is
claimed with a six-digit code sent to it by text (the plan's "Accounts"
section). The Android app was being finished by someone else while this was
written; what it does is taken from `android/README.md` and the plan, not from
running it. Read "Not verified" at the end before entering anything.

Counts are checked by `uv run python .artifact/src/check_copy.py` and by the
skill's `validate.py`.

## Needs Nicholas

| What | Value here | Why it is open |
|---|---|---|
| Privacy policy URL | https://facsimile.fyi/privacy | NOT YET LIVE. Play requires one for any app that handles personal data (the phone number). |
| Website | https://facsimile.fyi | NOT YET LIVE. |
| Support page | https://facsimile.fyi/support | NOT YET LIVE. |
| Terms | https://facsimile.fyi/terms | NOT YET LIVE. |
| Contact email (shown on the listing, required) | TBD (Nicholas) | The Primer's usual contact is support@artifact.com; not confirmed for this product. |
| Developer name on the listing | TBD (Nicholas) | Whatever the Play developer account says. |
| Account deletion URL | None | Play requires a web address where a person can ask for their account and data to be deleted, for any app with accounts. Nothing deletes a station or releases a number yet. |
| How Play's reviewers sign in | Undecided | App access: "All or some functionality is restricted". Needs a demo number with a fixed code, or another path. |
| Blocking and reporting | Not built | Play's user-generated content policy asks for in-app reporting and blocking. |
| Target age | TBD (Nicholas) | Recommended: 18 and over, since content between people is unmoderated. |
| Category | Social (recommended) | Communication is the other candidate. |
| Screenshots | Not captured | See "Screenshots still needed". |

## App name — 9 / 30

```
Facsimile
```

## Short description — 74 / 80

```
Claim your phone number as a fax station. Faxes print on a strip of paper.
```

## Full description — 1815 / 4000

```
A fax arrives. The line picks up, the motor starts, and a strip of paper feeds out of the slot one row at a time: URGENT across the top in heavy black, DO NOT LEAVE IN THE TRAY under it, then your name, the sender's, and a line about dinner on Saturday. The cutter drops. The print stays on the roll, torn edge and all.

Facsimile makes your phone number a fax station. You claim the number with a six-digit code sent to it by text. After that, anyone with a station can fax you, and you can fax any number that has been claimed.

Every fax is drawn the way a thermal printer draws it: black dots on white paper, 384 dots across. Photos become dots too. Nothing is grey and nothing is in colour.

TO SEND
- Write a message and address it to a contact, or type a number.
- Share text or photos from another app. People you faxed lately appear by name in the share sheet.

TO RECEIVE
- Open the app and whatever is waiting prints, with the handshake, the motor and the cut.
- Prints stay on the roll, on this phone. Scroll back through them.
- Put the latest fax on your home screen with the widget. The wallpaper shows around the paper.

WHAT IT DOES NOT DO
- It does not reach real fax machines or the telephone network. A fax goes only to a number someone has claimed in Facsimile.
- It does not send notifications. A fax that arrives while the app is closed is on the roll when you open it.
- It does not print on paper. The roll is on the screen.
- There are no feeds, likes or read receipts.

PRIVACY
The app does not read your contacts. To address a fax you pick one from the phone's own contact picker, which gives the app that one number. Only the number you choose is sent. The server holds a fax until it has printed at every station it was sent to, then deletes its contents, and keeps a record of who faxed whom and when. There are no ads, no analytics and no tracking.
```

## Release notes, first testing build (en-US) — 339 / 500

```
The first build of Facsimile.

- Claim your phone number as a station with a code sent by text.
- Fax any claimed number, from the app or from the share sheet.
- Faxes print on the roll with sound, and stay there.
- A widget shows the latest fax on the home screen.

Not in this build: notifications, blocking a sender, releasing a number.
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
| Category | Social (recommended) |
| Free or paid | Free (assumed), TBD (Nicholas) |
| Contains ads | No |
| App access | Restricted: a claimed number is needed. Instructions TBD (Nicholas). |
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
**Can users ask for their data to be deleted?** No, not yet. This has to be
answered truthfully and it blocks publishing; see "Needs Nicholas".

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
| Messages: Other in-app messages | The text of a fax. Held until printed at every station it was sent to or failed three times; three days at most. | `POST /api/v1/faxes`; R2. |
| Photos and videos: Photos | Photos in a fax, scaled to 576 px wide before upload. Held the same way. Optional. | `PUT /api/v1/photos/{id}`; R2. |

Not collected: location, financial info, health, web browsing, app activity,
app info and performance (no crash or diagnostics SDK), device or other IDs,
files and documents, calendar, audio.

Is the data processed ephemerally? No for all of the above; even fax content is
stored until it prints.

No Contacts row: from version code 3 the app holds no contacts permission.
A recipient is typed, or picked through the system's contact picker
(`ACTION_PICK` on `Phone.CONTENT_URI`), which grants read access to the one
row chosen and nothing else. The number a fax is addressed to still goes to
the server as `to` in `POST /api/v1/faxes` and is kept in D1 `transmissions`
while the fax is held; that is the address of a message the person sends, not
their address book. The picked name stays on the phone with the recent
recipients.

Permissions in the release manifest (version code 3, read back with `aapt2
dump badging`): `INTERNET`, `BLUETOOTH_SCAN` (`neverForLocation`),
`BLUETOOTH_CONNECT`, `BLUETOOTH` and `BLUETOOTH_ADMIN` (max SDK 30),
`WAKE_LOCK`, `ACCESS_NETWORK_STATE`, `RECEIVE_BOOT_COMPLETED`,
`FOREGROUND_SERVICE` (the last four from WorkManager), and the app's own
`DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION`. No `READ_CONTACTS`, so there is no
Contacts permission declaration in Console.

## Not verified

- **The Android app was not run.** No emulator was touched. What it does is from `android/README.md`.
- **Forms.** The iOS listing names the cover-sheet forms. This one does not, because `android/README.md` does not say the Android compose sheet has them.
- **Verification is described from the plan, not from code.**
- **The data safety answers for Twilio and for email** rest on the plan alone.
- **The manifest's permissions** were read back from the version code 3 release APK. Check them again if a later build adds any.
- **The icon after Play's mask.** `icon-512.png` is the wordmark across 84% of the width. Play rounds the corners; the wordmark should clear them, but it has not been seen in Console.
- **The name.** "Facsimile" may be taken on Play. Not checked.
