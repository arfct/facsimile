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

Claiming a number is proven by a code the Worker makes and texts to it
through Twilio Messaging. In production these are Workers secrets:

| Secret               | What                                                  |
| -------------------- | ----------------------------------------------------- |
| `TWILIO_ACCOUNT_SID` | The Twilio account                                    |
| `TWILIO_AUTH_TOKEN`  | Its auth token (HTTP Basic auth with the SID)         |
| `TWILIO_FROM`        | The verified toll-free number the codes are sent from |

The number must pass Twilio's toll-free verification before texts to US and
Canadian numbers are delivered; until then Twilio accepts each send and the
carrier blocks it (error 30032), so the app waits for a code that never comes.
So `ENABLE_PHONE`, a var in `wrangler.jsonc`, is `"false"` until the number is
approved: then no number can be claimed, by code or by token, and only email
addresses can. Asking for a code for a number, or claiming one, answers
`403 { "error": "phone-disabled" }`, and nothing is sent. Anything but `"true"`
is off.

Without all three, `POST /api/v1/verifications` and a claim by code answer
`503 { "error": "verification-unavailable" }`, and nobody can claim a number.

**Local development and tests** use `VERIFY_DEV_CODE` instead. Put it in
`.dev.vars` (not committed; `.dev.vars.example` has the names): with it set and
the Twilio secrets blank, no text is sent and that code is accepted. When all
three Twilio secrets are set it is ignored. It is never set in production.
`vitest.config.ts` sets `VERIFY_DEV_CODE=000000` and blanks the Twilio
secrets, so tests never reach Twilio; the Twilio client is tested against a
stubbed `fetch` (`test/twilio.test.ts`).

**The review account** is the Workers secret `REVIEW_ADDRESS`
(`wrangler secret put REVIEW_ADDRESS`), for Apple's and Google's app review.
The address is in App Store Connect's and Play's sign-in fields; the repo
does not hold it. It signs in with no code and needs neither Twilio nor
`EMAIL`; see [The review account](#the-review-account). Delete the secret to
turn it off. Tests set it to `review@example.com` in `vitest.config.ts`.

Email codes (below) need no secret: they go out through the `EMAIL`
binding (Cloudflare Email Sending, `send_email` in `wrangler.jsonc`) from the
var `SEND_FROM_EMAIL` (`hello@facsimile.fyi`), which needs facsimile.fyi
onboarded in Email Sending. `VERIFY_DEV_CODE` covers them too: with it set
(and no Twilio secrets) no mail is sent and the dev code is accepted.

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

| Path                        | What                                                                                                    |
| --------------------------- | ------------------------------------------------------------------------------------------------------- |
| `src/index.ts`              | Routes, accounts, sending, receiving                                                                    |
| `src/verify.ts`             | Codes for numbers: texted by Twilio Messaging over `fetch`, or the dev code                             |
| `src/codes.ts`              | Codes the Worker makes: six digits, hashed in D1, checked once                                          |
| `src/email.ts`              | Email-address machines (hidden): codes made, hashed, mailed and checked                                 |
| `src/review.ts`             | The review account: no-code sign-in, sample faxes, fax only itself                                      |
| `src/sample-fax.ts`         | The review account's sample faxes, text and picture                                                     |
| `src/machine.ts`            | `Machine` Durable Object (SQLite): one per machine, its queue and long poll                             |
| `src/store.ts`              | Finishing a transmission and deleting R2 content                                                        |
| `src/sanitize.ts`           | Payload filter with HTMLRewriter, to `src/allow.json`                                                   |
| `src/handle.ts`             | Handles: made, read and resolved                                                                        |
| `src/epson.ts`              | Epson Server Direct Print: the form, the print request XML, the response file, 1-bit rows               |
| `src/epson-render.ts`       | Draws a fax for an Epson printer with Browser Rendering (`@cloudflare/puppeteer`)                       |
| `src/links.ts`              | The page for a link to a person, and the two `.well-known` files                                        |
| `migrations/`               | D1 schema                                                                                               |
| `public/render/`            | The renderer; see its README                                                                            |
| `public/forms/`             | Form templates, bundled into `public/render/bundle.js`                                                  |
| `test/`                     | Vitest in the Workers runtime (`@cloudflare/vitest-plugin`)                                             |
| `scripts/assemble-site.mjs` | Puts `public/`, `../site`, the CrossPoint plugin and `../pi`'s installer in `.assets/`, which is served |
| `scripts/site-images.py`    | Remakes the site's pictures and textures from the store captures                                        |
| `test/site.test.ts`         | The pages, their headers, the 404 page and the print host                                               |
| `test/links.test.ts`        | Handles, `~` recipients, the link page and the `.well-known` files                                      |

## The site

The product's pages are in `../site` at the root of the repository: plain
HTML and CSS with no build step. This Worker serves them at `facsimile.fyi`.

- Static files are served from `.assets/` (ignored by git), which
  `scripts/assemble-site.mjs` fills with `public/` and then `../site` over it.
  Wrangler runs the script before `dev` and `deploy` (`build.command` in
  `wrangler.jsonc`) and `vitest.config.ts` runs it before the tests. It stops
  if a name is in both folders.
- `/`, `/privacy`, `/terms`, `/support` and `/printers` go to the Worker first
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
  X-Content-Type-Options and Permissions-Policy. `/render/*` is left out of
  the policy, because the renderer runs scripts.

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

**Ask for a code:** `POST /api/v1/verifications` with `{ number }`.

- `202`, no body. The Worker texts a six-digit code to the number through
  Twilio Messaging: `FACSIMILE CODE 123456. IT WORKS ONCE, FOR 10 MINUTES.`
  and a last line `@facsimile.fyi #123456`, for iOS and the browser to offer it.
- `403` `phone-disabled` for a number while `ENABLE_PHONE` is off.
- `400` `bad-number` if `number` is not E.164, or Twilio will not text it
  (not a mobile, a country not allowed, or the number texted STOP).
- `429` `too-many-requests` beyond 3 requests an hour for one number or 10 an
  hour from one client address (`CF-Connecting-IP`), or when Twilio's own
  request limit is reached.
- `503` `verification-unavailable` without the Twilio secrets (and no dev
  code), or when Twilio fails or refuses our credentials or our number.

The hourly limits are counted in D1 (`verification_requests`), one row per
request under `number:` or `address:` and a SHA-256 hex digest, never the
number or the address itself. Rows older than an hour are deleted on each
request. A request counts before the text is sent. Not the Workers rate
limiting binding: its period is 10 or 60 seconds, which cannot say "an hour".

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

The server stores no code and no number for it: `email_codes` (migration
`0003`, named before numbers used it) keys a number's row by SHA-256 of
`number:` and the number, and keeps SHA-256 of the key and the code. A code
lives 10 minutes, works once, dies at the fifth wrong guess, and is replaced
by the next one asked for. A failed send removes it. Checking a code does not
call Twilio, which bills the text only.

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
  mailed as plain text by `env.EMAIL.send(...)`, as a number's code is texted
  (`src/codes.ts`). No Twilio; claiming by email works with no Twilio secrets.
- D1 keeps only hashes (`email_codes`, migration `0003`): the key is SHA-256 of
  the address, the code is SHA-256 of the key and the code. A code lives 10
  minutes, works once, dies at the fifth wrong guess, and is replaced by the
  next one asked for. Expired rows are deleted whenever a code is asked for.
- The same hourly limits apply (3 per address, 10 per client).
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
  or it and its receipts are gone. Linking addresses moves the receipts of
  the merged account along with it.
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
