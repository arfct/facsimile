# Server

The `facsimile` Cloudflare Worker: accounts, sending, the per-machine queue,
and the renderer in `public/`. `npm run dev` runs it
locally. `npm run deploy` applies the D1 migrations and deploys it to
`facsimile.fyi` and `print.facsimile.fyi` in the Artifact Cloudflare account,
with the D1 database `facsimile` and the R2 bucket `facsimile-content`. A fax
is held 99 hours at most (`HOLD_MS`); the R2 bucket's lifecycle rule deletes
objects after 5 days, as a backstop.

CI deploys it the same way on every green push to `main` (the `deploy` job in
`.github/workflows/ci.yml`; `release-prod` is `auto`), so a deploy by hand is
only for a run that failed.

```
cp .dev.vars.example .dev.vars   # VERIFY_DEV_CODE=000000, no Twilio
npm install
npm run dev     # applies D1 migrations locally, then wrangler dev on :8791
PORT=8797 npm run dev            # the same on another port
npm run check   # Biome, tsc, forms bundle up to date, renderer, Vitest
```

Part of the renderer's check draws sheets in a headless Chrome
(`scripts/check-render.mjs`): the Mac app, one on the `PATH`, or the path in
`CHROME`. With none it says it skipped that part, and passes.

## Secrets

Claiming a number is proven by a code the Worker makes, texts to it and checks
itself. In production these are Workers secrets, set with
`npx wrangler secret put <name>`:

| Secret                      | What                                                          | Needed for                        |
| --------------------------- | ------------------------------------------------------------- | --------------------------------- |
| `CODE_KEY`                  | What codes and numbers are hashed with: 32 characters or more | Every way of texting              |
| `TWILIO_ACCOUNT_SID`        | The Twilio account                                            | Both `twilio-` ways               |
| `TWILIO_AUTH_TOKEN`         | Its auth token (HTTP Basic auth with the SID)                 | Both `twilio-` ways               |
| `TWILIO_VERIFY_SERVICE_SID` | The Verify service (`VA...`), with custom codes on            | `SMS_DELIVERY` `twilio-verify`    |
| `TWILIO_FROM`               | The toll-free number, approved for codes                      | `SMS_DELIVERY` `twilio-messaging` |
| `TELNYX_API_KEY`            | A Telnyx API v2 key                                           | `SMS_DELIVERY` `telnyx-verify`    |
| `TELNYX_VERIFY_PROFILE_ID`  | The Verify profile (a UUID)                                   | `SMS_DELIVERY` `telnyx-verify`    |

And these are vars in `wrangler.jsonc`:

| Var             | What                                                                               |
| --------------- | ---------------------------------------------------------------------------------- |
| `ENABLE_PHONE`  | `"true"` lets numbers be claimed. Anything else answers `403 phone-disabled`       |
| `SMS_DELIVERY`  | `"twilio-verify"`, `"twilio-messaging"` or `"telnyx-verify"`                       |
| `TEXTS_PER_DAY` | The most texts in 24 hours, over everyone. `"0"` stops them. 200 when not a number |

With a setting missing, `POST /api/v1/verifications` and a claim by code answer
`503 { "error": "verification-unavailable" }` for a number, and the log line
`verifier-unset` names the missing settings. See [Texting codes](#texting-codes).

**Local development and tests** use `VERIFY_DEV_CODE` instead. Put it in
`.dev.vars` (not committed; `.dev.vars.example` has the names): with it set and
the Twilio and Telnyx secrets blank, no text is sent and that code is accepted.
When all of the provider secrets for any one value of `SMS_DELIVERY` are set, it
is ignored, even if `CODE_KEY` is missing. It is never set in production.
`vitest.config.ts` sets `VERIFY_DEV_CODE=000000` and blanks the Twilio and
Telnyx secrets, so tests never reach either; the adapters are tested against a
stubbed `fetch` (`test/twilio.test.ts`, `test/telnyx.test.ts`).

**The review account** is the Workers secret `REVIEW_ADDRESS`
(`wrangler secret put REVIEW_ADDRESS`), for Apple's and Google's app review.
The address is in App Store Connect's and Play's sign-in fields; the repo
does not hold it. It signs in with no code and needs neither a text
provider nor `EMAIL`; see [The review account](#the-review-account). Delete the secret to
turn it off. Tests set it to `review@example.com` in `vitest.config.ts`.

Email codes (below) need no secret: they go out through the `EMAIL`
binding (Cloudflare Email Sending, `send_email` in `wrangler.jsonc`) from the
var `SEND_FROM_EMAIL` (`hello@facsimile.fyi`), which needs facsimile.fyi
onboarded in Email Sending. `VERIFY_DEV_CODE` covers them too: with it set
(and no Twilio or Telnyx secrets) no mail is sent and the dev code is accepted.

## Texting codes

The Worker owns the code; Twilio or Telnyx only carries it. `src/phone-codes.ts`
makes, stores and checks codes, and each value of `SMS_DELIVERY` has one adapter
(`src/delivery.ts` for Twilio, `src/telnyx.ts` for Telnyx). A code does not
record which adapter sent it, so a code sent before `SMS_DELIVERY` changes is
still good after.

- **`twilio-verify`** posts the code to Twilio Verify as `CustomCode`. Verify's own
  check is never called. Its template gives the words of the text. Verify keeps
  its own 10-minute verification for the number, and a different code needs
  that one
  [canceled first](https://www.twilio.com/docs/verify/api/verification#update-a-verification-status),
  so the Worker cancels it before it sends again. After a good check it reports
  `approved`, which Twilio
  [recommends](https://www.twilio.com/docs/verify/api/customization-options)
  for custom codes. A failed report does not fail the claim.
- **`twilio-messaging`** texts the code from `TWILIO_FROM`, in the words of
  `codeText`. Verify's Fraud Guard does not cover it: the Worker's limits and
  the account's SMS geo permissions do.
- **`telnyx-verify`** posts the code to
  [Telnyx Verify](https://developers.telnyx.com/api-reference/verify/trigger-sms-verification)
  as `custom_code`, with `timeout_secs` at the code's own 10 minutes. Telnyx's
  check is never called, so its verifications expire unanswered. The docs show
  no way to cancel one, and do not say what a second code does while the first
  is pending.

There is no falling back from one to another, because that could text twice.
Verify is for codes only. Any other text, such as a notice, goes another way.

**Errors.** The pages read for this (Twilio Verify's Verification and
customization pages and Telnyx's SMS verification reference, 2027-01-01)
document no idempotency key, so the Worker never sends again
by itself:

| What happened                                   | The code       | Answer                                              |
| ----------------------------------------------- | -------------- | --------------------------------------------------- |
| The provider took it                            | good           | `202`                                               |
| No answer in 10 seconds, or a 5xx               | good           | `202`, logged `code-uncertain`: it may have gone    |
| Asked again within 30 seconds                   | good, the same | `202`, nothing sent, logged `code-repeat`           |
| The provider refused the number                 | none           | `400 bad-number`                                    |
| The provider refused the country                | none           | `400 unsupported-destination`                       |
| The provider's own limit                        | none           | `429 too-many-requests`                             |
| The provider refused us, or its fraud guard did | none           | `503`, logged `verifier-failed` with its error code |
| Twilio Verify's cancel before a resend failed   | the old one    | `503`, nothing sent                                 |

Telnyx documents a 400 for this endpoint and not which codes come with it. The
adapter reads them from its
[general list](https://developers.telnyx.com/docs/development/api-fundamentals/api-errors),
and one it does not know answers `503`.

**Where.** Set by `SMS_DELIVERY` in `src/destinations.ts`. Any other number
answers `400 unsupported-destination`, counts against no limit and is not sent
to the provider, whose own list of countries applies as well.

| `SMS_DELIVERY`                      | Numbers texted                                                     |
| ----------------------------------- | ------------------------------------------------------------------ |
| `twilio-verify`, `twilio-messaging` | The US, its territories and Canada                                 |
| `telnyx-verify`                     | The US without its territories, and mobiles in Australia and Japan |

The territories are left out for Telnyx because its profile lists countries by
ISO code and they have their own (`PR`, `GU`). Canadian and US numbers are told
apart by area code, from NANPA's report of 2027-01-01. A new Canadian area code
passes as US until it is added.

### Turning texts on

`ENABLE_PHONE` is `"true"` and codes go through Twilio Verify. On 2027-01-01,
from a local server, real texts arrived, a resend replaced the first code, and
each code worked once. A claim from the apps was not part of that. These are the
steps for Twilio Verify, as for a new account; for Telnyx, see
[Using Telnyx](#using-telnyx).

1. Set `CODE_KEY` and the Twilio secrets for `twilio-verify`. Make the key in the
   password manager and paste it at the prompt. Changing it later kills the
   codes of the last 10 minutes and starts the limits again.
2. In Twilio, check that the service has Enable Custom Verification Code on
   (error 60204 otherwise), that Fraud Guard is at Standard or Max, which are
   [the levels that cover custom codes](https://www.twilio.com/docs/verify/preventing-toll-fraud/sms-fraud-guard),
   and that geo permissions allow only the US and Canada. Set a usage trigger
   on spend: `TEXTS_PER_DAY` counts requests, not cost.
3. Upgrade the account. A trial account texts only recipients verified in it
   (error 21608).
4. Try it with `npm run dev`, the secrets in `.dev.vars`, and one phone of our
   own, on iPhone and Android: a first code, a resend after 30 seconds, a claim,
   and a second phone on the same number. Check in Verify's logs that the first
   verification is `canceled` and the last `approved`. With RCS on for the
   service, try a phone that has it: the docs do not say how custom codes behave
   there.
5. Set `ENABLE_PHONE` to `"true"` and merge it. CI deploys every green push to
   `main`, migrations first.
6. Watch the logs for `verifier-failed`, `code-uncertain` and `code-limited`.
   To stop, set `ENABLE_PHONE` to `"false"`, or `TEXTS_PER_DAY` to `"0"` to stop
   texts and leave codes already sent good. Both take a deploy.

### Changing to Programmable Messaging

Only once Twilio has approved the toll-free number for sending codes. Before
that Twilio accepts each message and the carrier blocks it (error 30032), so
the app waits for a code that never comes and the Worker sees no error.

1. In Twilio, check that the number's toll-free verification is approved and
   that its use case is verification codes.
2. Set the secret `TWILIO_FROM`, in E.164. Keep the Verify secret, to go back.
3. Try it with `SMS_DELIVERY=twilio-messaging` in `.dev.vars` and a phone of our
   own, and see `delivered` in the message's log in Twilio.
4. Set `SMS_DELIVERY` to `"twilio-messaging"` in `wrangler.jsonc` and deploy. Codes
   already sent stay good. Verify is not told how they ended, and its open
   verifications expire.
5. To go back, set it to `"twilio-verify"` and deploy.

### Using Telnyx

Live delivery is untested. As of 2027-01-01 the Facsimile Verify profile sends
SMS to the US, Australia and Japan only, and **its daily spend limit is not
enabled**: what Telnyx can charge in a day is held only by the limits
[below](#accounts) and `TEXTS_PER_DAY`, which counts requests and not cost.

1. Set the secrets. Each command asks for the value, so neither goes in the
   shell history. The profile ID is not a credential; it is kept out of this
   public repository and is in the Telnyx portal, on the Verify profile.

   ```sh
   npx wrangler secret put TELNYX_API_KEY
   npx wrangler secret put TELNYX_VERIFY_PROFILE_ID
   ```

   `CODE_KEY` is needed too. Keep the one that is set, if there is one: a new
   one kills the codes already sent. The Twilio secrets can stay.
2. In Telnyx, turn on the profile's daily spend limit
   (`daily_spend_limit_enabled`, `daily_spend_limit` in USD). Check that its
   allowed destinations are still the US, Australia and Japan. A country added
   there also needs adding in `src/destinations.ts`.
3. Check the profile's message template. Telnyx's
   [default](https://developers.telnyx.com/docs/identity/verify/quickstart) is
   "Your verification code is" and the code, without the name Facsimile.
4. Name Telnyx as a processor of phone numbers, next to or in place of Twilio,
   in `site/privacy.html`, `site/support.html`, and the privacy answers in
   `.artifact/app-store/listing.md` and `.artifact/play/listing.md`. They name
   only Twilio now.
5. Try it with `npm run dev`, `SMS_DELIVERY=telnyx-verify` and the secrets in
   `.dev.vars`, and a phone of our own in each country: a first code, a second
   one after 30 seconds while the first is pending, and a claim. Check in
   Telnyx that each send is one text. What Telnyx asks of senders in Australia
   and Japan was not checked.
6. Set `SMS_DELIVERY` to `"telnyx-verify"` in `wrangler.jsonc`, and
   `ENABLE_PHONE` to `"true"` if it is off, and deploy. Codes already sent stay
   good. Numbers in Canada and the US territories stop getting codes.
7. Watch the logs for `verifier-failed`, `code-uncertain`, `code-refused` and
   `code-limited`. `verifier-failed` with error `40020` means Telnyx took the
   traffic for fraud and has blocked codes for 24 hours; `10009` is a bad key.
8. To go back, set `SMS_DELIVERY` to `"twilio-verify"` and deploy.

## Push secrets

Push (see [the plan](../docs/plans/2026-12-14-push.md)) is off for a platform
until its secrets are set. A fax is sent the same without them: the push is
skipped with a log line.

| Secret                | What                                                                            |
| --------------------- | ------------------------------------------------------------------------------- |
| `APNS_KEY_P8`         | The APNs auth key (`.p8`), the whole PEM                                        |
| `APNS_KEY_ID`         | That key's ID                                                                   |
| `APNS_TEAM_ID`        | The Apple developer team ID                                                     |
| `FCM_SERVICE_ACCOUNT` | A Firebase service account's JSON (`client_email`, `private_key`, `project_id`) |

iOS needs the first three together. The Worker signs an ES256 token with the
key, reuses it for 50 minutes, and posts to `api.push.apple.com` (or
`api.sandbox.push.apple.com` for a sandbox token) with topic
`com.artifact.facsimile`. Android needs `FCM_SERVICE_ACCOUNT`: the Worker signs
an RS256 JWT for the `firebase.messaging` scope, exchanges it at
`oauth2.googleapis.com/token`, keeps the access token until it nearly expires,
and posts to FCM HTTP v1. Tests generate throwaway keys; no key is committed.

## Layout

| Path                        | What                                                                                                                         |
| --------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `src/index.ts`              | Routes, accounts, sending, receiving                                                                                         |
| `src/verify.ts`             | Codes for numbers: made, sent and checked, or the dev code                                                                   |
| `src/phone-codes.ts`        | Codes for numbers in D1: keyed hashes, used once, guesses counted                                                            |
| `src/delivery.ts`           | How a code is texted: Twilio Verify or Programmable Messaging                                                                |
| `src/telnyx.ts`             | How a code is texted: Telnyx Verify                                                                                          |
| `src/limits.ts`             | Limits on asking for codes, counted in D1                                                                                    |
| `src/destinations.ts`       | The numbers a code may be texted to, by `SMS_DELIVERY`                                                                       |
| `src/codes.ts`              | Making codes, and the codes for email addresses in D1                                                                        |
| `src/email.ts`              | Email-address machines (hidden): codes made, hashed, mailed and checked                                                      |
| `src/review.ts`             | The review account: no-code sign-in, sample faxes, fax only itself                                                           |
| `src/sample-fax.ts`         | The review account's sample faxes, text and picture                                                                          |
| `src/machine.ts`            | `Machine` Durable Object (SQLite): one per machine, its queue and long poll                                                  |
| `src/store.ts`              | Finishing a transmission and deleting R2 content                                                                             |
| `src/sanitize.ts`           | Payload filter with HTMLRewriter, to `src/allow.json`                                                                        |
| `src/handle.ts`             | Handles: made, read and resolved                                                                                             |
| `src/epson.ts`              | Epson Server Direct Print: the form, the print request XML, the response file, 1-bit rows                                    |
| `src/epson-render.ts`       | Draws a fax for an Epson printer with Browser Rendering (`@cloudflare/puppeteer`)                                            |
| `src/links.ts`              | The page for a link to a person, and the two `.well-known` files                                                             |
| `migrations/`               | D1 schema                                                                                                                    |
| `public/render/`            | The renderer; see its README                                                                                                 |
| `public/forms/`             | Form templates, bundled into `public/render/bundle.js`                                                                       |
| `test/`                     | Vitest in the Workers runtime (`@cloudflare/vitest-plugin`)                                                                  |
| `scripts/assemble-site.mjs` | Puts `public/`, `../site`, the CrossPoint plugin, `../pi`'s installer and `../tools/fax-line` in `.assets/`, which is served |
| `scripts/site-images.py`    | Remakes the site's pictures and textures from the store captures                                                             |
| `test/site.test.ts`         | The pages, their headers, the 404 page and the print host                                                                    |
| `test/links.test.ts`        | Handles, `~` recipients, the link page and the `.well-known` files                                                           |

## The site

The product's pages are in `../site` at the root of the repository: plain
HTML and CSS with no build step. This Worker serves them at `facsimile.fyi`.

- Static files are served from `.assets/` (ignored by git), which
  `scripts/assemble-site.mjs` fills with `public/` and then `../site` over it.
  Wrangler runs the script before `dev` and `deploy` (`build.command` in
  `wrangler.jsonc`) and `vitest.config.ts` runs it before the tests. It stops
  if a name is in both folders.
- `/`, `/privacy`, `/terms`, `/support` and `/machines` go to the Worker first
  (`run_worker_first`), which hands them to the static files, except on
  `print.facsimile.fyi`, where it answers `404 {"error":"not-found"}`. The
  other site files (`/style.css`, `/img/*`, `/favicon.png`) and an unknown
  path's 404 page are answered without the Worker, so they are served on
  both hosts.
- `html_handling` gives the paths without `.html`, and `/privacy.html`
  redirects to `/privacy`. `not_found_handling` answers an unknown path with
  `404.html` and status 404. Unknown `/api/*` and `/v1/*` paths still get the
  JSON error.
- `../site/_headers` sets the response headers on every static file: a
  Content-Security-Policy that allows this origin only, Referrer-Policy,
  X-Content-Type-Options and Permissions-Policy. `/render/*` and `/fax-line/*`
  are left out of the policy, because their pages run scripts.
- `/fax-line/` is the fax line sound simulator, copied from `../tools/fax-line`.
  Nothing on the site links to it, and it is marked `noindex`.

### Links to a person

`docs/plans/2026-12-12-deep-links.md` is the design. The Worker answers these
on `facsimile.fyi` and answers `404 {"error":"not-found"}` on
`print.facsimile.fyi`. They are in `run_worker_first`; `/to/*` is listed in
all four cases of `to`, since the patterns are case-sensitive and the links
are not.

- `GET /to/<handle>/<name>`, in any case, with or without the name: a page in
  the site's look with the name, a line on what Facsimile is, and where to get
  the app. No script; the Worker sets the same headers as `site/_headers`.
  The name is percent-decoded, upper-cased and HTML-escaped, and left out when
  it is over 32 characters. The handle is never looked up, so the page is the
  same for a known and an unknown handle.
- `GET /.well-known/apple-app-site-association`: `application/json`, app ID
  `TVA9Z8LD95.com.artifact.facsimile`, components `/to/*` and `/r/*` with
  `caseSensitive: false`, and `webcredentials` for the same app ID, which
  shares saved passwords and passkeys between the site and the iOS app.
- `GET /.well-known/assetlinks.json`: `application/json`, package
  `com.artifact.facsimile`, relations `handle_all_urls` (App Links) and
  `get_login_creds` (credential sharing), with the four SHA-256 fingerprints
  in Play Console's generated file: the debug keystore's
  (`~/.android/debug.keystore`, alias `androiddebugkey`) and the release
  signing keys Play Console lists. `ASSET_LINKS` in `src/links.ts` holds them.

To preview: `npm run dev`, then open `http://localhost:8791/`. A change in
`../site` is picked up while it runs.

## API

Requests and responses are JSON. Errors are `{ "error": "<code>" }`. Every
call except asking for a code and claiming by code needs
`Authorization: Bearer <token>`.

### Accounts

**Ask for a code:** `POST /api/v1/verifications` with `{ number, session }`.
`session` is optional: a UUID the app makes at each launch and does not store.

- `202`, no body. The Worker texts a six-digit code to the number (see
  [Texting codes](#texting-codes)). Asked again within 30 seconds for a number
  whose code is still good, it answers `202` and sends nothing.
- `403` `phone-disabled` for a number while `ENABLE_PHONE` is off.
- `400` `bad-number` if `number` is not E.164, or the provider will not text it
  (a landline, or the number texted STOP). `400` `unsupported-destination` if
  codes are not texted [there](#texting-codes). `400` `bad-session` if `session` is not a lower-case UUID.
- `429` `too-many-requests` beyond a limit below, or at the provider's own.
- `503` `verification-unavailable` without the settings (and no dev code), when
  the provider fails or refuses us, or beyond `TEXTS_PER_DAY`.

| Limit                                                  | Codes           | For     |
| ------------------------------------------------------ | --------------- | ------- |
| One number or email address                            | 3 an hour       | both    |
| One client address (`CF-Connecting-IP`; an IPv6 `/64`) | 10 an hour      | both    |
| One `session`                                          | 5 an hour       | both    |
| One number                                             | 6 in 24 hours   | numbers |
| Numbers that differ only in the last four digits       | 10 an hour      | numbers |
| Everyone                                               | `TEXTS_PER_DAY` | numbers |

The session limit holds an honest app only: a script can leave `session` out or
change it. Nobody is signed in yet at this step, so the server has no session
of its own to count.

The limits are counted in D1 (`verification_requests`), one row per request
and limit under a hash, never the number or the address itself: HMAC-SHA-256
with `CODE_KEY`, or plain SHA-256 without it. Rows are deleted after an hour,
or a day for the two daily limits. A request counts against every limit or, when
one is full, against none. It counts before the text is sent. Not the Workers
rate limiting binding: its period is 10 or 60 seconds, which cannot say "an
hour".

**Claim:** `POST /api/v1/machines` with `{ name, number, kind, width, code }`.

- `number` is E.164 (`+14155550142`), `kind` is `phone` or `bridge`, `width`
  is the machine's dots (96 to 4096), `name` is 1 to 32 characters, `code` is
  the digits texted to the number.
- `201` `{ id, token, number, name, kind, width, handle }`. The token is shown
  once and stored as a SHA-256 hash. `handle` is the address's handle (below).
- Optional `transport`: absent or `null` for a machine that polls, or
  `"epson-sdp"` for an Epson printer that fetches its own faxes (Receiving,
  [Epson Server Direct Print](#epson-server-direct-print)). `epson-sdp` needs
  `kind` `bridge` (else `400` `bad-kind`) and `width` 576 (else `400`
  `bad-width`); any other value is `400` `bad-transport`. Its `201` adds
  `transport` and `epson_id`, shown once.
- `403` `phone-disabled` for a number while `ENABLE_PHONE` is off, by code or
  by token.
- `403` `code-rejected` for a wrong, used or expired code. A code dies at
  the fifth wrong guess.
- `400` `bad-code` if `code` is not a string of 4 to 10 digits.
- `503` `verification-unavailable` as above.

A claimed number takes another machine with a fresh code; that is how a
second phone joins. A machine that cannot read a text (a bridge, a printer)
is added with no `code` and the token of a machine already on that number.
Without a code:

- `401` `verification-required` with no token, or a token that is no
  machine's.
- `403` `forbidden` with the token of a machine on another number.

**Rename:** `PATCH /api/v1/machines/me` with `{ name }` and the machine's
token. Renames the calling machine only, not others on its number.

- `name` is checked as in a claim: control characters dropped, trimmed, 1 to
  32 characters.
- `200` `{ id, name }`, the name as stored.
- `400` `bad-name`; `401` `unauthorized` with no token, or a token that is no
  machine's. Unverified machines and the review account may rename.
- The header of a fax is the sender's name when it is polled, so faxes still
  held for printing, and journals, show the new name.

**Verified numbers.** A machine made with a code is verified; one added with
a token is verified if the machine whose token it used is. Machines claimed
before verification existed are not. Only a machine on a verified number can
send: `POST /api/v1/faxes` and `PUT /api/v1/photos/{id}` answer
`403 { "error": "unverified" }` otherwise. Receiving is not restricted.

The server stores no code and no number for it: `phone_codes` (migration
`0015`) keys a number's row by HMAC-SHA-256 of the number with `CODE_KEY`, and
keeps the same of the key and the code. A copy of the database without the
secret cannot be searched for either. A code lives 10 minutes, works once, dies
at the fifth wrong guess, and is replaced by the next one sent. Two claims at
once cannot both use a code, and guesses at once are each counted. Checking a
code does not ask Twilio.

#### Handles

Each claimed address has one handle: 10 characters of Crockford base32
(`0-9A-Z` without `I`, `L`, `O`, `U`), 50 bits from `crypto.getRandomValues`,
in the table `handles` (migration `0005`). Every machine on the address shares
it. Anyone holding it can fax the address without learning it.

- **Delivery to machines.** The claim response has `handle`, made then if the
  address has none. Every poll response, `200` or `204`, carries the
  machine's handle in the `Facsimile-Handle` header, made then if the address
  has none: that is how a machine claimed before handles gets one. A
  transmission's `to.handle` is the same value.
- **Read case-insensitively,** with `I` and `L` as `1` and `O` as `0`. The
  server gives a handle back in canonical form: upper case, no substitutes.
- **No lookup.** No endpoint turns a handle into an address or a name.
- A sender's handle is made when it sends, if it has none, so `from.handle`
  is always set on its faxes.

#### Email addresses (hidden)

An email address works wherever a number does: as `number` in
`POST /api/v1/verifications` and `POST /api/v1/machines`, and as any `to` in
`POST /api/v1/faxes`. The apps do not mention it. A value with an `@` is an
address: checked simply (one `@`, a dotted domain, at most 254 characters),
stored lower-cased, otherwise `400 bad-number` (`bad-to` in a send). It is
masked like a number (`m***@example.com`) in every response, printed by the
renderer where the number would be (cut to 24 characters around `...` when
longer, to fit the strip), and never logged.

- The Worker makes the code itself: six digits from `crypto.getRandomValues`,
  mailed as plain text by `env.EMAIL.send(...)` (`src/codes.ts`). No Twilio; claiming by email works with no Twilio secrets.
- D1 keeps only hashes (`email_codes`, migration `0003`): the key is SHA-256 of
  the address, the code is SHA-256 of the key and the code. A code lives 10
  minutes, works once, dies at the fifth wrong guess, and is replaced by the
  next one asked for. Expired rows are deleted whenever a code is asked for.
- The hourly limits above marked "both" apply.
- `503` `verification-unavailable` without the `EMAIL` binding (and no dev
  code), or when the send fails.

#### The review account

`REVIEW_ADDRESS` (a Workers secret) is for Apple's Beta App
Review and App Review and Google Play's review. In `src/review.ts`:

- `POST /api/v1/verifications` for it sends nothing, counts nothing and
  answers `200 { "codeRequired": false }`. The apps then claim at once with
  no `code`. Other numbers and addresses still answer `202`, no body.
- `POST /api/v1/machines` for it needs no `code` and accepts any (older
  builds show the code step). Limited to 10 claims an hour per client address
  (`verification_requests`, `review:` keys), then `429 too-many-requests`.
- Each machine claimed on it receives the faxes in `src/sample-fax.ts`, in
  order, from the house machine (`FACSIMILE.FYI`, id `house`, made on first
  use; it can never be claimed or faxed and no token matches it), and nothing
  held from earlier. So every sign-in shows the same roll. The samples are
  ordinary faxes: deleted once printed, and a new sign-in gets new copies.
- It faxes only itself (any other `to` is `403 review-only`), and only the
  sending machine receives it, so two reviewers' devices do not mix. Nobody
  else can fax it: from anyone else it is `404 unclaimed`, by number or handle.

### Sending

| Request                                                                                          | Response                                                                                                        |
| ------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------- |
| `PUT /api/v1/photos/{uuid}`, body the image, `content-type` jpeg/png/webp/gif/heic, 2 MB at most | `201`                                                                                                           |
| `POST /api/v1/faxes` `{ id, to: [addresses or ~handles], html, photos: [uuids] }`                | see below                                                                                                       |
| `GET /api/v1/faxes/{id}/report`                                                                  | `{ id, ref, pending: [{ to }], transmissions: [{ id, to, start, duration, state, result, reason, attempts }] }` |
| `GET /api/v1/faxes/{id}/receipts`                                                                | `{ id, receipts: [{ to, delivered, viewed, printed }] }`; `404` below                                           |
| `DELETE /api/v1/faxes/{id}`                                                                      | `{ deleted, out }`; `404` below                                                                                 |
| `GET /api/v1/faxes/{id}/link`, `POST` to print, `GET …/link/photos/{n}`                          | "Faxes in messages" below                                                                                       |

`POST /api/v1/faxes`:

- Every machine on each claimed number in `to` gets one transmission.
- A number or email address nobody has claimed gets no transmission. The fax
  is held for it (table `pending`): a machine claimed on it within 99 hours
  of the send gets the fax, as below. Nothing is sent to the address.
- `201` `{ id, ref, transmissions: [{ id, to }], recipients: [{ to, status }] }`.
  `recipients` has one entry per distinct number: `status` 201 (delivered to
  its machines), 202 (held until it is claimed), or 404 with
  `error: "unclaimed"` (an unknown handle, or the review address).
- `404` `{ error: "unclaimed", recipients }` when every entry of `to` is 404.
  Nothing is stored.
- An entry of `to` may be `~` and a handle (`~7K3M9QXA2F`, any case, `I`/`L`
  for `1` and `O` for `0` accepted). It goes to every machine on the address
  the handle stands for. An unknown handle is `404` `unclaimed` for that
  recipient, as an unclaimed number is; a malformed one is `400` `bad-to`.
  `recipients[].to`, `transmissions[].to` and the report's `to` say
  `~HANDLE` in canonical form, never the address. An address named twice,
  once by number and once by handle, gets one transmission per machine,
  under the first form given.
- `id` is the client's UUID. Sending the same `id` again returns `200` with
  the first result (without `recipients`); a different sender gets `409`.
- `html` is filtered to the allowlist (`src/allow.json`); an `article` over
  16 KB after filtering is `413` `html-too-large`. A request over 256 KB is
  `413` `too-large` before that.
  `img src` must be `photo:N` with N below the number of `photos`.
- `html` may hold up to four `article` elements. The first is the sender's own
  sheet, empty for none; each later one is an attached fax, forwarded or sent
  again ([the payload](../docs/plans/2026-12-29-forward-and-resend.md#the-payload-exactly)).
  An attached one needs `data-attached` (`forward` or `again`) and may not be
  inside another; any other later `article`, and a fifth, is removed and its
  content kept. Its other attributes (`attached` in `src/allow.json`) are each
  dropped alone when malformed: a number must be masked as a poll gives it, or
  `~` and a handle; a handle and a `ref` in the form the server writes; a date
  ISO 8601 with a time zone; a name 96 characters at most, since a 32-character
  name can grow in upper case. The server does not check that the attached
  fax was ever sent.

### Faxes in messages

A fax sent in an iMessage ([plan](../docs/plans/2027-01-01-messages-faxes.md))
has no address. `POST /api/v1/faxes` takes `link: { secret, prints }` in place
of `to`: 43 base64url characters the phone made, kept as a SHA-256 in
`fax_links`, and how many accounts may print it, 1 to 32.

The secret is the `Facsimile-Secret` header of each request below. Cloudflare's
logs keep URLs and headers, and redact a header only when its name contains
`auth`, `jwt`, `key`, `secret` or `token`. A wrong secret is `404`, as is a fax
that was deleted by its sender or sent over 99 hours ago.

- `GET …/link`, with or without a machine's token: `{ id, claim, receipt, left,
  fax }`. `claim` is how far it got with the caller's account (null until it
  prints it, `waiting`, `delivered`). `receipt` is how far it got with anyone,
  for the sending account only (`waiting`, `delivered`, `printed`, `viewed`).
  `left` is how many more accounts may print it. `fax` is as a poll answers it,
  without `to`, and null once it is deleted.
- `POST …/link`, with a machine's token: the fax goes to every machine of the
  account. `201`; `200` when the account already did; `409` `all-printed` when
  none is left.
- `GET …/link/photos/{n}`: a photo.

The sender's report and receipts give `to` as `MESSAGES`, never who printed it.
The fax is deleted when everyone who may has printed it, or at 99 hours. Faxes
of the review account open only for that account, and it opens no others.

`/f/{id}` is the page for people without the app. The secret is after the `#`;
`site/message-fax.js` reads it there and draws the fax with the renderer.

#### Receipts

What the sender is told after delivery: DELIVERED, VIEWED, PRINTED
(`docs/plans/2026-12-20-viewed-printed.md`). When a transmission ends `OK`,
before the fax is deleted, `finish` in `src/store.ts` writes a row to
`receipts` (`migrations/0013_receipts.sql`): the transmission, the fax ID,
the sending account, `to` as the report says it (the address or `~HANDLE`),
the receiving machine, `delivered`, `viewed` and `printed` (milliseconds or
null) and the fax's send time. No content and no names. The cron deletes
receipts 99 hours after the fax was sent, whether or not the fax still
exists; until then they outlive the fax, which the report does not.

- `GET /api/v1/faxes/{id}/receipts`, any machine of the sending account:
  `{ id, receipts: [{ to, delivered, viewed, printed }] }`, times ISO 8601 or
  null, one entry per recipient delivered to on any machine, each time the
  first on any of them (`[]` while the fax
  exists and none is yet). `404` when the fax was not sent from this account,
  or it and its receipts are gone. An address taken by another account
  leaves the receipts with the account that sent the fax.
- `POST /v1/transmissions/{id}/receipt` `{ event }`, the receiving machine's
  token: `"viewed"` (the sheet was on screen in the app) or `"printed"` (a
  receipt printer printed it). `204` when recorded or recorded before; the
  first time is kept. `404` when there is no receipt for that transmission
  and this machine: not delivered yet, someone else's, or older than 99
  hours. `400` `bad-event` for anything else.
- A Pi (`kind` `bridge`) confirms `printed` after its printer took the
  sheet, so its receipt is delivered and printed at once. An Epson Server
  Direct Print job is printed when the response file says it succeeded; one
  settled as `sent-unconfirmed` is delivered only. A phone confirms once the
  fax is on its roll and reports viewed and printed itself, unless its
  RECEIPTS setting is off.
- What a sender reads is per recipient, never per machine. The send's and the
  report's `transmissions` have one entry per `to`: `OK` once any machine has
  it, `FAIL` only when all failed. `reason` is `expired`, `deleted` or null: a
  machine's own reason, which may name its printer, is not passed on.
- A transmission without a receipt (ended
  before this) reads as delivered on the phone.

#### Deleting a sent fax

`DELETE /api/v1/faxes/{id}`, any machine of the sending account, as the
report (`docs/plans/2026-12-21-print-and-delete.md`). The phone calls it
when the sender deletes a fax from SENT that has a recipient not final, or
that was sent less than 99 hours ago.

- Each transmission still `queued` leaves its machine's queue (`cancel` in
  `src/machine.ts`) and ends `FAIL` with reason `deleted`. Each address the
  fax is held for (`pending`) is dropped, so a machine claimed on it later
  gets nothing.
- A transmission already `sent` (out to a machine) cannot be recalled: the
  machine has the fax. It finishes as it would, and a receipt is written if
  it ends `OK`.
- The fax's receipts are deleted. Then the fax is deleted as any fax whose
  deliveries are over (`deleteFaxIfDone`); with a transmission still out,
  that happens when it finishes.
- `200` `{ deleted, out }`: `deleted` counts the recipients cancelled, `out`
  those with a transmission still out. `404` when
  the fax was not sent from this account, or it and its receipts are gone;
  the phone takes that as done.

### Receiving

| Request                                                         | Response                                                             |
| --------------------------------------------------------------- | -------------------------------------------------------------------- |
| `GET /v1/machines/{id}/poll?wait=25`                            | `200` transmission, or `204` after up to `wait` seconds (25 at most) |
| `GET /v1/transmissions/{id}/photos/{n}`                         | the image; `404` once the fax is deleted                             |
| `POST /v1/transmissions/{id}/printed`                           | `204`                                                                |
| `POST /v1/transmissions/{id}/failed`, optional `{ reason }`     | `204`                                                                |
| `POST /v1/transmissions/{id}/receipt` `{ event }`               | `204`; `404` with no receipt for it and this machine                 |
| `GET /v1/machines/{id}/journal`                                 | `{ transmissions: [{ id, ref, from, start, result }] }`, no content  |
| `POST /v1/epson`, a form                                        | Epson Server Direct Print, below                                     |
| `PUT /v1/machines/{id}/push` `{ platform, token, environment }` | `204`; `400` `bad-platform`, `bad-token` or `bad-environment`        |
| `DELETE /v1/machines/{id}/push`                                 | `204`                                                                |

A transmission is as in the plan, with handles:
`{ id, ref, from: { name, number, handle }, to: { name, number, handle }, date, html, photos }`.
Names are upper case; numbers are masked (`+151****0188`). `from.handle` is
the sender's handle, for replying (`~` and it in `to`) and for the link on a
cover sheet; `to.handle` is the receiving machine's own. The journal's `from`
has `handle` too. Every poll response carries the machine's handle in the
`Facsimile-Handle` header.

**Push.** `PUT /v1/machines/{id}/push` registers the install's push token:
`platform` is `"ios"` or `"android"`, `token` the APNs device token (hex) or
FCM registration token, and `environment` (iOS only) `"sandbox"` or
`"production"`, the default. It replaces the machine's earlier token, and
takes the token from any other machine that held it. `DELETE` removes it. Both
need the machine's own bearer token. When a fax is queued for a machine
(`POST /api/v1/faxes`, or held faxes delivered at a claim), the Worker pushes
once per machine after the response, with `ctx.waitUntil`: iOS gets an alert
(`INCOMING FAX`, `FROM <NAME>`, with the fax's `ref` as a top-level custom
key so the app can remove the alert once the fax prints) and a background push; Android gets one
high-priority data message `{ kind: "fax" }`. A token APNs answers 410 or 400
`BadDeviceToken` for, or FCM 404 `UNREGISTERED`, is deleted. A failed push
never fails the send. Tokens are in `push_tokens` (`migrations/0008_push.sql`);
no machine row is ever deleted, so a token goes only by `DELETE` or as dead.

Each poll that hands out a transmission is an attempt. A `failed` report, or
a poll while a transmission is still out unconfirmed, puts it back at the end
of the machine's queue, with its `reason` set (`unconfirmed` for the poll).
There is no limit on attempts: a transmission is held until it is `OK`, or
until 99 hours after the fax was sent (`HOLD_MS` in `src/store.ts`).

A machine claimed on a number also gets a transmission for each fax to that
number that is still held: sent within 99 hours and not done at every machine
it went to. A phone set up again after a fax was sent still receives it. A
fax sent to the number before anyone claimed it is held the same way: the
first machine claimed on it within 99 hours gets it, its `pending` row is
deleted, and later machines on the number find it by that transmission. The
report lists such an address under `pending` until then.

A cron trigger every 15 minutes (`expireHeld` in `src/index.ts`) ends each
transmission of a fax sent more than 99 hours ago as `FAIL`, reason
`expired`, deletes the `pending` rows and receipts of faxes sent that long
ago, and deletes photos uploaded that long ago and never sent. When
every transmission of a fax is done (OK or FAIL) and it is held for no
unclaimed address, its HTML and photos are
deleted from R2, and every row about it is deleted from D1 (`deleteFaxIfDone`
in `src/store.ts`) but its receipts (above). What is kept is the fax's ID and reference number in
`fax_ids`, for 99 hours from when it was sent: a `POST /api/v1/faxes` retried
with that ID gets `200` with its `ref` and no transmissions, and is not
delivered again. After deletion, the report is `404`, the journal no longer
lists it, and `printed` or `failed` on its transmissions is `404`. The report
and the journal show only faxes still held.

Logs are JSON lines with IDs and counts only: never a number, a name, a
code or a token.

#### Epson Server Direct Print

An Epson TM-m30III can be a machine of its own, with no phone or Pi awake on
its network: it asks the Worker for faxes over HTTPS on an interval, prints
what it gets, and posts the result (Epson's Server Direct Print;
`docs/plans/2026-12-20-epson-server-direct-print.md`).

**Claim.** A phone on the address claims it with its own token:
`POST /api/v1/machines`, `Authorization: Bearer <phone token>`,
`{ name, number, kind: "bridge", width: 576, transport: "epson-sdp" }`. The
`201` is the usual claim plus `transport: "epson-sdp"` and `epson_id`, `ep_`
and 24 base64url characters (18 random bytes), 27 in all. The printer never
sees the machine's own token: Web Config's ID field may be short, and
Epson's other ID fields stop at 30 characters. Only the Epson ID's SHA-256
is kept (`machines.epson_key_hash`, unique; `migrations/0011_epson.sql`).
The machine shows in the account's machine list like a bridge, with
`transport: "epson-sdp"`, and `seen` from its requests. It receives what any
machine on the address receives.

**Web Config.** On the printer's page (`http://<printer address>/`, signed
in), TM-Intelligent, Server Direct Print, Server 1: URL
`https://print.facsimile.fyi/v1/epson`, interval 5 seconds, ID the
`epson_id`, Server Authentication on, password empty. URL Encode may be on
or off.

**`POST /v1/epson`**, `application/x-www-form-urlencoded`, fields
`ConnectionType`, `ID`, `Name` and, for `SetResponse`, `ResponseFile`. Both
hosts answer it. An `ID` that is not a printer's Epson ID (a machine token
included) is `401` with no body, and touches no queue. Every answer to a
printer is `200`.

- `GetRequest`: first, a transmission still out to the printer, with no
  result, is settled `OK` with reason `sent-unconfirmed` and not offered
  again. The printer posts the result of a job before it asks again, so a
  missing result was lost after the printer had the job; at most once wins.
  The journal marks it `unconfirmed: true`. Then at most one transmission is
  handed out: `text/xml; charset=utf-8`,
  `<PrintRequestInfo Version="3.00">` with one `<ePOSPrint>`: `devid`
  `local_printer`, `timeout` 60000, `printjobid` the transmission ID as its
  16 bytes in base64url (22 characters; Epson allows 1 to 30 of `A-Z a-z 0-9
  _ - .`), and `<epos-print>` holding the fax as `<image mode="mono">` bands
  of up to 1024 rows, 576 dots wide, then `<feed line="3"/>` and
  `<cut type="feed"/>`, as the apps feed and cut on this printer. Nothing
  queued is `200` with no body. Phones and the Pi keep the poll's rule:
  one still out goes back in the queue.
- `SetResponse`: the `PrintResponseInfo` names each job by `printjobid`.
  `success="true"` is `printed`; `success="false"` is `failed` with reason
  `epson:<code>`, back in the queue. A rejection of the whole request,
  `<ServerDirectPrint><Response Success="false">`, fails the job out with
  `epson:<ErrorSummary>`: back in the queue, except `Data size is exceeded`,
  which ends it `FAIL` (it would be rejected every time). A result for a job
  not out to this printer is ignored. The form is read either way URL Encode
  is set: the response file may come raw, encoded once, or encoded twice.

**Drawing.** The printer cannot run the renderer, so the Worker draws each
fax for it with Cloudflare Browser Rendering (the `BROWSER` binding,
`@cloudflare/puppeteer`, `src/epson-render.ts`), the way the Pi does:
`https://facsimile.fyi/render/` at 576 pixels, `window.facsimile.render`
with the poll's transmission JSON and the photos as data URLs, a screenshot
at one pixel per dot clipped to the size it returns, then in the page a
canvas that thresholds each dot's luminance at 128 (as `Threshold.swift`
and the Pi) and packs the rows. The bitmap is kept in R2 at
`epson/<transmission id>.bin`, `width` and `height` in its custom metadata,
drawn with `ctx.waitUntil` when the transmission is queued and, if missing,
at `GetRequest`. It is deleted with the fax's HTML and photos. A
transmission that cannot be drawn is not handed out: the request gets no
body and the transmission stays queued; at the third failure
(`transmissions.render_failures`) it ends `FAIL`, reason `render`.
