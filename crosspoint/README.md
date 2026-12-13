# CrossPoint plugin

`facsimile/` is the SD-card plugin that puts a machine's newest fax on a CrossPoint e-reader's sleep screen (`docs/plans/2026-12-13-crosspoint.md`). The apps install it over the reader's file-transfer web server, into `/plugins/facsimile/`, with a `config.json` beside it:

```json
{ "server": "https://print.facsimile.fyi", "token": "rd_..." }
```

The token comes from `POST /v1/machines/{id}/reader` and reads only that machine's screen. The apps bundle these files; keep their copies in step with this folder.

To install by hand, copy `facsimile/` to `/plugins/` on the card and write `config.json` into it.
