# Facsimile: review notes

For Beta App Review (external TestFlight) and App Review, version 1.0, as the
code is at commit 38d3942. The first part is the text for the Notes field. The
second part is for us: what is likely to be rejected, and what has to be
decided before anything is submitted. Revised 2026-12-14.

## Notes field — 3899 / 4000

```
Facsimile is a small messaging app in the form of a fax machine. A person claims an address as a "fax number", and their phone becomes a "machine". Anyone with a machine can send a fax to any claimed address. A fax is text and photos, drawn in black dots 384 across, and shown as a strip of thermal receipt paper that prints down the screen with sound. It does not connect to the telephone network or to real fax machines; "fax" is the app's word for a message.

SIGNING IN
The app asks for a name and a FAX NO. For now a FAX NO. is an email address: the app mails a six-digit code from hello@facsimile.fyi and takes it on a second step. Phone numbers are switched off on our server, and the form says EMAIL FOR NOW. PHONE SUPPORT COMING SOON. There is no password.
Review account: type arfct.test@gmail.com in the FAX NO. field, any name, and tap VERIFY. No code is needed and no mail is sent: it signs in at once.

TO SEE A FAX PRINT
As soon as the review account signs in, three sample faxes from Facsimile print down the roll. Every sign-in gets the same three. To send one yourself, tap the pencil at the bottom left of the roll, type arfct.test@gmail.com in TO, write a message and tap SEND. It prints on the roll within a few seconds. The review account can fax only itself, nobody else can fax it, and ADD NUMBER is refused for it.

NOTIFICATIONS
After sign-in the app asks to show notifications. When a fax is sent to a person, our server sends an alert through APNs that reads INCOMING FAX, with the sender's handle (a ten-character code, not their address) or NEW FAX. It carries no part of the fax. The app removes the alert once that fax has printed. A second, silent push asks the app to fetch the fax. Refusing notifications changes nothing else: faxes print when the app is opened.

BACKGROUND MODES
- remote-notification: the silent push above.
- fetch: background refresh collects waiting faxes.
- bluetooth-central: an added receipt printer reconnects when it is switched on, so a waiting fax can print on paper.

PERMISSIONS
- Contacts: asked only when you choose a recipient. Contacts are read on the device to fill the picker. Only the one address chosen is sent to our server. Refusing leaves typing an address.
- Bluetooth: asked when you add a receipt printer under ADD MACHINE.
- Local Network: asked only if you tap SEARCH NETWORK or add a printer by address. Some receipt printers take print jobs on the local network at port 9100.

HARDWARE, ALL OPTIONAL
Review needs none of it. Without a printer, faxes print on the screen.
- Receipt printers are added under the gear, FAX MACHINES, ADD MACHINE. Three have been tested: Core Innovations CTP500, NETUM NT-861 and Phomemo M02. A fourth kind, the P1 mini printer, is built in and untested. Several can be saved; one is the DEFAULT.
- E-READER, under the gear: pairs a CrossPoint e-reader by a code or QR link (facsimile.fyi/r/...), so the reader shows the newest fax when it sleeps.

WHAT ELSE TO KNOW
- NUMBERS, under the gear: a person can add more addresses, each proven with its own code, and choose the DEFAULT that their faxes are sent from.
- Links of the form facsimile.fyi/to/... open the app to add a person by their handle.
- The share extension accepts text, one link and up to four images.
- The widget shows the latest print.
- Sound: the print plays three short sounds. They follow the silent switch.
- There are no purchases, no ads, no analytics and no third-party SDKs.
- Encryption: HTTPS only.
- Fax contents are deleted from our server once printed at every machine they were sent to, and after 99 hours at most.
- Reports of a fax or a sender are taken at support@artifact.com. There is no blocking in the app yet.
- Deleting an account: there is no control in the app yet. https://facsimile.fyi/support#delete says how to have a machine and its faxes deleted by email.

CONTACT
support@artifact.com
```

## Risks, plainly

1. **The widget's glass tile uses private WidgetKit API, and App Review may reject the app for it.** `ios/FacsimileWidget/TransparentWidgetBackground.m` hooks WidgetKit's private XPC class, intercepts `getAllCurrentDescriptorsWithCompletion:` and rewrites the private `CHSWidgetDescriptor` so the system draws no platter behind the print. Every name is looked up at run time. This breaks guideline 2.5.1 (public APIs only). The upload check may also flag the selector names before a person looks at it. The Notes field above does not mention it; whether to say so, to ship the store build with the standard platter, or to submit as it is, is Nicholas's decision. The fifth screenshot shows the glass tile, so it changes if the hook is removed. The file is still in `ios/FacsimileWidget/` at 38d3942; whether it is compiled into the release build was not checked again.

2. **Review signs in with the review account.** `arfct.test@gmail.com` (the `REVIEW_ADDRESS` var in `server/wrangler.jsonc`) signs in with no code: `POST /api/v1/verifications` answers `{ "codeRequired": false }` and both apps claim at once (`server/src/index.ts`, `ios/Facsimile/SetupView.swift`). Each sign-in receives the same three sample faxes (`server/src/sample-fax.ts`). Anyone who reads these notes can sign in as it too: it can fax only itself, nobody can fax it, it can link no address, and claims are limited to 10 an hour per client address (`server/src/review.ts`). In App Store Connect's sign-in fields: user name `arfct.test@gmail.com`, password "No code needed"; the same in Play's App access. Read from the code, not tried against production.

3. **No blocking or reporting.** Anyone with a machine can fax any claimed address, with any text and photo. Guideline 1.2 asks for a way to report content, a way to block a person, contact details, and action on reports within 24 hours. Neither is built. Expect a rejection from App Review; Beta App Review is usually lighter but applies the same rule.

4. **Account deletion is by email, not in the app.** Guideline 5.1.1(v) asks for deletion to start in the app. https://facsimile.fyi/support#delete tells a person to email support@artifact.com. NUMBERS removes an address, but not the last one, and no endpoint deletes a machine.

5. **No privacy policy in the app.** Guideline 5.1.1(i) asks for the link in the app and in App Store Connect. No Swift file under `ios/` contains `/privacy`.

6. **The privacy policy does not mention push.** `site/privacy.html` (last updated December 12) names Cloudflare and Twilio and says nothing of Apple's push service or the device token. The App Privacy answers in `listing.md` declare the token. Reviewers compare the label, the manifest and the policy. The site also still says the app sends no notifications.

7. **The app says "phone" and takes only email.** The subtitle and the site speak of phone numbers; setup says EMAIL FOR NOW. PHONE SUPPORT COMING SOON. Guideline 2.3 asks the listing to match the app, and Apple has rejected copy that promises what is coming. The description says "Phone numbers are not accepted yet" and promises no date. Turning `ENABLE_PHONE` on needs the Twilio secrets.

8. **Features outside the listing.** The e-reader, network printers and links to a person are not in the description. Guideline 2.3.1 forbids hidden features, so the Notes field tells review about each.

9. **Three background modes.** `fetch`, `bluetooth-central` and `remote-notification`. The Notes field says what each is for. Guideline 2.5.4 asks that each be used for its purpose.

10. **No privacy manifest.** `ios/` has no `PrivacyInfo.xcprivacy`. The App Privacy answers in `listing.md` should be mirrored in one.

11. **The alert may outlive its fax.** `docs/plans/2026-12-14-push.md` says iOS cannot remove an alert that arrives after the print finished, and that removal was not verified on a device. The Notes field says the app removes the alert once the fax has printed.

12. **Push in production.** `ios/Facsimile/Facsimile.entitlements` has `aps-environment` `development`. Whether the store build is signed for `production`, and whether the deployed server holds the APNs key, was not checked.
