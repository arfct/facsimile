# facsimile
A small social network of faxes: friends send content to each other's thermal receipt printers, addressed by phone number.

## Raspberry Pi

`pi/` makes a Raspberry Pi a Facsimile machine that prints on a network
receipt printer. To install it, on the Pi:

```sh
curl -fsSL https://facsimile.fyi/pi/install.sh | sh
```

Setup and the commands are in `pi/README.md`.

## Site

`site/` is the product's website, served at `facsimile.fyi` by the Worker in
`server/`. It is plain HTML and CSS with no build step and no script, and it
loads nothing from another origin. It is set to look like a document that has
been through a fax machine: two colours, with dot screens in place of grey.

The site is deliberately fictional. It is set in a world where the fax machine
won, and its history and figures are invented. The product's status, printers
and limits stay literal. [`docs/design/lore.md`](docs/design/lore.md) is the
anchor for that world; new lore goes there first.

| Path                | What                                                                       |
| ------------------- | -------------------------------------------------------------------------- |
| `site/index.html`   | `/`: what Facsimile is, its features, what leaves the phone, how to get it |
| `site/privacy.html` | `/privacy`: the privacy policy                                             |
| `site/terms.html`   | `/terms`: the terms of service                                             |
| `site/support.html` | `/support`: common questions and the contact address                       |
| `site/404.html`     | Served with status 404 for any unknown path                                |
| `site/style.css`    | The one stylesheet                                                         |
| `site/_headers`     | Response headers, read by Cloudflare's static assets                       |
| `site/img/`         | Product captures put through a halftone, the textures, the link-preview card |
| `site/favicon.png`  | The icon                                                                   |

The fonts are the renderer's, at `/fonts`. To preview, run `npm run dev` in
`server/` and open `http://localhost:8791/`; see "The site" in
`server/README.md` for how it is served. The pictures and textures are made by
`server/scripts/site-images.py` from the store captures.

Not settled, and to settle before release: the privacy policy and the terms
were drafted from the code and need a legal read; the terms name no governing
law; neither page gives a postal address or a minimum age.

## Releases

Both apps show the same version, `MARKETING_VERSION` in `ios/project.yml`.
The build number is the commit count from git (`scripts/build-number.sh`), so
nothing is committed for a release, and each build records its commit; setup
shows both. `scripts/release.sh ios|android` builds a release, refusing
uncommitted changes and a number not above the store's newest. Details in
`ios/README.md` and `android/README.md`.

## License

MIT. See `LICENSE`.
