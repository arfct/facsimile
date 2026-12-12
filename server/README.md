# Server

The `facsimile` Cloudflare Worker: accounts, sending, the per-station queue,
and the renderer in `public/`. `npm run dev` runs it
locally. `npm run deploy` applies the D1 migrations and deploys it to
`facsimile.fyi` and `print.facsimile.fyi` in the Artifact Cloudflare account,
with the D1 database `facsimile` and the R2 bucket `facsimile-content`, whose
lifecycle rule deletes objects after 3 days.

```
npm install
npm run dev     # applies D1 migrations locally, then wrangler dev on :8791
npm run check   # Biome, tsc, forms bundle up to date, Vitest
```

No secrets are needed.

## Layout

| Path              | What                                                                        |
| ----------------- | --------------------------------------------------------------------------- |
| `src/index.ts`    | Routes, accounts, sending, receiving                                        |
| `src/machine.ts`  | `Machine` Durable Object (SQLite): one per station, its queue and long poll |
| `src/store.ts`    | Finishing a transmission and deleting R2 content                            |
| `src/sanitize.ts` | Payload filter with HTMLRewriter, to `src/allow.json`                       |
| `migrations/`     | D1 schema                                                                   |
| `public/render/`  | The renderer; see its README                                                |
| `public/forms/`   | Form templates, bundled into `public/render/bundle.js`                      |
| `test/`           | Vitest in the Workers runtime (`@cloudflare/vitest-plugin`)                 |

## API

Requests and responses are JSON. Errors are `{ "error": "<code>" }`. Every
call except claiming needs `Authorization: Bearer <token>`.

### Accounts

`POST /api/v1/stations` with `{ name, number, kind, width }`.

- `number` is E.164 (`+15105550188`), `kind` is `phone` or `bridge`, `width`
  is the station's dots (96 to 4096), `name` is 1 to 32 characters.
- `201` `{ id, token, number, name, kind, width }`. The token is shown once and
  stored as a SHA-256 hash.
- `409` `{ error: "number-claimed" }` if the number is claimed, unless the
  request carries the token of a station on that number: then a second station
  is added to the number and `201` is returned.

The claim is not verified (see the plan).

### Sending

| Request                                                                                          | Response                                                                                     |
| ------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------- |
| `PUT /api/v1/photos/{uuid}`, body the image, `content-type` jpeg/png/webp/gif/heic, 2 MB at most | `201`                                                                                        |
| `POST /api/v1/faxes` `{ id, to: [numbers], html, photos: [uuids] }`                              | see below                                                                                    |
| `GET /api/v1/faxes/{id}/report`                                                                  | `{ id, ref, transmissions: [{ id, to, start, duration, state, result, reason, attempts }] }` |

`POST /api/v1/faxes`:

- Every station on each claimed number in `to` gets one transmission.
- `201` `{ id, ref, transmissions: [{ id, to }], recipients: [{ to, status }] }`.
  `recipients` has one entry per distinct number: `status` 201, or 404 with
  `error: "unclaimed"`.
- `404` `{ error: "unclaimed", recipients }` when no number in `to` is claimed.
  Nothing is stored.
- `id` is the client's UUID. Sending the same `id` again returns `200` with
  the first result (without `recipients`); a different sender gets `409`.
- `html` is filtered to the allowlist; over 16 KB after filtering is `413`.
  `img src` must be `photo:N` with N below the number of `photos`.

### Receiving

| Request                                                     | Response                                                             |
| ----------------------------------------------------------- | -------------------------------------------------------------------- |
| `GET /v1/stations/{id}/poll?wait=25`                        | `200` transmission, or `204` after up to `wait` seconds (25 at most) |
| `GET /v1/transmissions/{id}/photos/{n}`                     | the image; `410` after the transmission is done                      |
| `POST /v1/transmissions/{id}/printed`                       | `204`                                                                |
| `POST /v1/transmissions/{id}/failed`, optional `{ reason }` | `204`                                                                |
| `GET /v1/stations/{id}/journal`                             | `{ transmissions: [{ id, ref, from, start, result }] }`, no content  |

A transmission is as in the plan:
`{ id, ref, from: { name, number }, to: { name, number }, date, html, photos }`.
Names are upper case; numbers are masked (`+151****0188`).

Each poll that hands out a transmission is an attempt. A `failed` report, or
a poll while a transmission is still out unconfirmed, offers it again. After
the third attempt the next failure ends it as `FAIL`. When every transmission
of a fax is done (OK or FAIL), its HTML and photos are deleted from R2.

Logs are JSON lines with IDs and counts only.
