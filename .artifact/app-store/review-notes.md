# Facsimile: review notes

For Beta App Review (external TestFlight) and App Review. The first part is the
text for the Notes field. The second part is for us: what is likely to be
rejected, and what has to be decided before anything is submitted.

## Notes field — 2427 / 4000

```
Facsimile is a small messaging app in the form of a fax machine. A person claims a phone number as a "station". Anyone with a station can send a fax to any claimed number. A fax is text and photos, drawn in black dots 384 across, and shown as a strip of thermal receipt paper that prints down the screen with sound. It does not connect to the telephone network or to real fax machines; "fax" is the app's word for a message.

SIGNING IN
The app asks for a name and a phone number, texts a six-digit code to the number, and takes the code on a second step. There is no password.
Review account: type arfct.test@gmail.com in the FAX NO. field, any name, and continue. No code is needed: it signs in at once. (If a code screen appears, any six digits work.)

TO SEE A FAX PRINT
As soon as the review account signs in, three sample faxes from FACSIMILE.FYI print down the roll: a welcome with a picture, how to send, and a short note. Every sign-in gets the same three. To send one yourself, open the FAX sheet from the button at the bottom left of the roll, type arfct.test@gmail.com in TO, write a message and tap SEND. It prints on the roll within a few seconds. The review account can fax only itself.

WHAT TO KNOW
- Contacts: the app asks for contacts only when you choose a recipient. Contacts are read on the device to fill the picker. Only the one number chosen is sent to our server. Refusing access leaves typing a number.
- An email address also works in the FAX NO. field, at setup and as a recipient. The code is then sent by email from hello@facsimile.fyi. The app does not advertise this.
- Background fetch is used to collect waiting faxes. There are no push notifications.
- The share extension accepts text, one link and up to four images.
- Sound: the print plays three short sounds. They follow the silent switch.
- There are no purchases, no ads, no analytics and no third-party SDKs.
- Encryption: HTTPS only.
- Fax contents are deleted from our server once printed at every station they were sent to, and after 99 hours at most.
- Printer: a Bluetooth receipt printer (Core Innovations CTP500) can be attached under the gear on the roll. It is optional. Without one, faxes print on the screen, and review needs no printer.
- Deleting an account: there is no control in the app yet. https://facsimile.fyi/support#delete says how to have a station and its faxes deleted by email.

CONTACT
support@artifact.com
```

## Risks, plainly

1. **The widget's glass tile uses private WidgetKit API, and App Review may reject the app for it.** `ios/FacsimileWidget/TransparentWidgetBackground.m` hooks WidgetKit's private XPC class (`_TtCC9WidgetKit24WidgetExtensionXPCServer14ExportedObject`), intercepts `getAllCurrentDescriptorsWithCompletion:` and rewrites the private `CHSWidgetDescriptor` so the system draws no platter behind the print. Every name is looked up at run time. This breaks guideline 2.5.1 (public APIs only). The upload check may also flag the selector names before a person looks at it. The Notes field above does not mention it; whether to say so, to ship the store build with the standard platter, or to submit as it is, is Nicholas's decision. Internal TestFlight has no review, so the first internal build is not blocked by this. The fifth screenshot shows the glass tile, so it changes if the hook is removed.

2. **Review signs in with the review account, once the server is deployed.** `arfct.test@gmail.com` (the `REVIEW_ADDRESS` var in `server/wrangler.jsonc`) signs in with no code and no Twilio, and each sign-in receives the same three sample faxes (`server/src/sample-fax.ts`); see `server/README.md`. It needs the server deployed with it. Builds made before it still show the code step, where any six digits work. Anyone who reads these notes can sign in as it too: it can fax only itself and nobody can fax it, so it reaches no one, and claims are limited to 10 an hour per client. `VERIFY_DEV_CODE` stays development only. In App Store Connect's sign-in fields: user name `arfct.test@gmail.com`, password "No code needed"; the same in Play's App access.

3. **No blocking or reporting.** Anyone with a station can fax any claimed number, with any text and photo. Guideline 1.2 asks for a way to report content, a way to block a person, contact details, and action on reports within 24 hours. The plan says mute and block are not designed. Expect a rejection from App Review; Beta App Review is usually lighter but applies the same rule.

4. **Account deletion is by email, not in the app.** Guideline 5.1.1(v) asks for deletion to start in the app. https://facsimile.fyi/support#delete tells a person to email support@artifact.com. There is no screen and no server endpoint that releases a number or deletes a station.

5. **No privacy policy in the app.** Guideline 5.1.1(i) asks for the link in the app and in App Store Connect. `https://facsimile.fyi/privacy` is live (200 on 2026-12-12). Whether a screen in `ios/` links to it was not checked again.

6. **A feature the app does not mention.** An email address can be claimed and faxed. Guideline 2.3.1 forbids hidden features, so the Notes field tells review about it. The listing, What to Test and the screenshots do not mention it, as decided.

7. **No privacy manifest.** `ios/` has no `PrivacyInfo.xcprivacy`. The App Privacy answers in `listing.md` should be mirrored in one.

8. **The Twilio account does not exist yet.** Without its secrets the server refuses every claim by phone number (`503 verification-unavailable`), so testers cannot get past setup with a number. The review account and email addresses do not need Twilio.

9. **The name.** "Facsimile" may be taken on the App Store. Not checked: checking means signing in to App Store Connect.
