# .artifact

Everything Facsimile shows the outside world that is not the app itself: the
icon, the store listings, the screenshots and the scripts that make them. The
layout is the one in the Artifact Primer (`products.md`, "The .artifact folder").

Nothing here has been uploaded. It was prepared on 2026-12-12 for the first
TestFlight build and the first Google Play testing build, version 0.1.
Builds are numbered from git, not by hand: `scripts/release.sh` builds and
checks each release (`ios/README.md` and `android/README.md`, "Version and
build numbers" and "Release builds").

| Path | What it is |
|---|---|
| `facsimile.md` | The catalogue entry for artifact.com/catalog/facsimile, imported by arfct/catalogue-artifact. Its images sit beside it: `fired.png` (the card image, rendered from `docs/design/cusco/fired.svg`), `roll.png`, `photo-fax.png` and `widget.png` (from the App Store captures), and `bath.png` and `fax-effect.png` (from `site/img/bath.png` and `network.png`). |
| `icon.png` | The app icon, 1024 x 1024, unmasked. A copy of `ios/Facsimile/Assets.xcassets/AppIcon.appiconset/AppIcon.png`. |
| `app-store/listing.md` | Every App Store Connect and TestFlight field and answer, with character counts. Starts with what Nicholas has to decide. |
| `app-store/review-notes.md` | The notes for App Review and Beta App Review, and the risks to settle before submitting. |
| `app-store/iphone-6.3/` | Five screenshots, 1206 x 2622, from the iPhone 18 Pro simulator. The required set. |
| `app-store/iphone-6.9/` | The same five, 1320 x 2868, from the iPhone 18 Pro Max simulator. |
| `play/listing.md` | Every Play Console field and answer, with character counts. |
| `play/icon-512.png` | The Play listing icon, 512 x 512. |
| `play/feature-graphic-1024x500.png` | The Play feature graphic. |
| `src/make_art.py` | Draws `icon.png`, the Play icon and the feature graphic from the app icon and the logo. |
| `src/check_copy.py` | Counts every field in the two listings against its limit. |
| `src/finish.py` | Flattens chosen simulator captures to RGB and names them in order. |
| `src/shots/` | `capture.sh` plays the five scenes on a simulator; the small Xcode project types into the FAX sheet for the compose picture; `photo.jpg` is the photo in the photo fax (a generated picture, not a person's). |

Not here yet: Play screenshots (`play/phone-*.png`, `tablet7-*.png`,
`tablet10-*.png`), iPhone Duo screenshots, the App Store header and search
images, and the social cards (`social/`).
The lists of what is missing are in the two `listing.md` files.

## To regenerate

```sh
uv run --with pillow --with fonttools --with brotli python .artifact/src/make_art.py
uv run python .artifact/src/check_copy.py
uv run --with pillow python /Users/artifact/Code/ops/plugins/artifact/skills/app-store-assets/scripts/validate.py .artifact/app-store --no-ipad
uv run --with pillow python /Users/artifact/Code/ops/plugins/artifact/skills/play-store-assets/scripts/validate.py .artifact/play
```

Screenshots: build the app for testing as `ios/README.md` says, start a local
server, then `sh .artifact/src/shots/capture.sh <simulator-udid> <scratch-dir>`
and pick frames with `finish.py`. The header of `capture.sh` has the details.
