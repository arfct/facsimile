# Photo dithering

A sender picks how each attached photo turns into dots, and whether its levels are stretched first. The FAX sheet's photo preview swipes between the methods, in black and white at the dots the photo prints at. The receiving machine's renderer does the dithering, at its own width, as before; the payload names the method.

## The methods

In the order the preview swipes through them. The first is the default for a new photo.

1. `dbs`: direct binary search (Analoui and Allebach, 1992). It starts from Floyd–Steinberg and toggles a dot, or swaps it with one of its eight neighbours, wherever that brings the dots closer to the photo as the eye blurs both. The eye is a Gaussian of sigma 1.2 dots, cut off at 6 dots. It stops after a pass that changes nothing, or after 8 passes. On the waterfall test photo at 368 dots it scored 0.019 against Floyd–Steinberg's 0.024 and Atkinson's 0.064 (root-mean-square difference after the eye's blur; lower is closer). It takes 147 ms in Node for a 368 × 490 photo on Magritte.
2. `floyd-steinberg`: error diffusion, 7, 3, 5 and 1 sixteenths.
3. `atkinson`: error diffusion that drops a quarter of the error, which raises contrast. What every photo printed as before this plan, and what a photo with no method named still prints as.
4. `bayer`: ordered dithering with the 8 × 8 Bayer matrix.
5. `halftone`: a clustered-dot screen at 45°, two dots per 8 × 8 tile, 5.7 dots apart. On a 203 dpi head that is 36 lines per inch.

The comparison sheets that led here, with the blue-noise and electrostatic methods that were left out, are at `https://magritte.blue-sun.ts.net/previewer/2026-12-13/facsimile-dithers/` (tailnet only).

## Options

Three switches under the preview, each off for a new photo and each applying to the photo shown. They apply in this order.

1. `AUTO LEVELS`: luminance is stretched so the darkest 1% of pixels is black and the lightest 1% white, from an integer histogram.
2. `HIGH CONTRAST`: the cheap scanner of a 1990s fax. A smoothstep S-curve sends luminance below 64 to black and above 192 to white, leaving only the midtones to dither.
3. `STANDARD MODE`: Group 3's 98 lines per inch, half the 196 of fine mode. Each pair of rows is averaged, dithered as one row and printed twice; an odd last row stands alone. Across, a 203 dpi head already matches Group 3's 8 dots per millimetre, so nothing changes there. DBS still judges the halved image with a round eye, so in this mode it shows short vertical streaks; the other methods look as they would on a fax.

Left out, from the same list of fax effects: paper and ink tone (the paper is real), dropout streaks and skew (on a real print they read as a faulty printer), and a TO: field in the TTI line (a forms change, not a photo one).

## The payload

```html
<img src="photo:0" data-dither="dbs" data-levels data-contrast data-standard>
```

Both sanitisers (`server/src/sanitize.ts` and `render.js`) keep `data-dither` when it names a method in `src/allow.json`'s `dither` list, and the three flags with empty values. Anything else on an `img` is removed as before.

## One implementation, three copies

`server/public/render/dither.js` is the reference. The apps port it for the preview: `ios/ShareUI/Dither.swift` and `android/app/src/main/java/com/artifact/facsimile/Dither.kt`. Given the same luminance, the three must give the same dots. `tools/dither-fixtures/dither.json` holds 75 cases (three inputs, five methods, five combinations of options), luminance in and dots out, written by `server/scripts/dither-fixtures.mjs`; `npm run check` and both apps' unit tests compare against it.

What can still differ is the scaling. Each platform scales the photo with its own drawing code, so the preview and the print can disagree by a dot here and there. The preview is 368 dots wide, a 384-dot machine's printable width; a wider machine dithers at its own width.

## Order of release

The server's sanitiser removes attributes it does not know, so the server ships before an app that sends `data-dither`. A receiver whose app predates this plan ignores the attributes and prints Atkinson.
