# Photo dithering

A sender picks how each attached photo turns into dots, and whether its levels are stretched first. The FAX sheet's photo preview swipes between the methods, in black and white at the dots the photo prints at. The receiving machine's renderer does the dithering, at its own width, as before; the payload names the method.

## The methods

In the order the preview swipes through them. The first is the default for a new photo.

1. `von-b` (Von B): direct binary search tuned for a thermal head. The eye is Näsänen's at 203 dpi and 30 cm. The error is scored on two models of the printer, square dots (0.8) and dots that darken each white edge-neighbour by 0.05 (0.2), against a photo sharpened by an unsharp mask (0.5, sigma 0.7) whose ends are eased so a few dots stay in near-white and a few holes in near-black. Floyd–Steinberg seeds it; six passes take toggles and swaps that cost up to a falling, hashed bar, then greedy passes run until nothing pays, searching again only near a change. It is the CPU port of the prototype in `tools/gpu-dither/` (first called Lattice) and was judged with `tools/dither-eval`. On Magritte a 576 × 800 photo takes 1.34 s in Node (best of seven), against 144 ms for DBS in the same run. At 50% grey it draws a maze of one-dot lines where DBS draws a checkerboard. Added 2026-12-20. First and the default for a new photo since 2026-12-20; Atkinson was the default before.
2. `atkinson`: error diffusion that drops a quarter of the error, which raises contrast. What every photo printed as before this plan, and what a photo with no method named still prints as.
3. `dbs`: direct binary search (Analoui and Allebach, 1992). It starts from Floyd–Steinberg and toggles a dot, or swaps it with one of its eight neighbours, wherever that brings the dots closer to the photo as the eye blurs both. The eye is a Gaussian of sigma 1.2 dots, cut off at 6 dots. It stops after a pass that changes nothing, or after 8 passes. On the waterfall test photo at 368 dots it scored 0.019 against Floyd–Steinberg's 0.024 and Atkinson's 0.064 (root-mean-square difference after the eye's blur; lower is closer). It takes 147 ms in Node for a 368 × 490 photo on Magritte.
4. `floyd-steinberg`: error diffusion, 7, 3, 5 and 1 sixteenths.
5. `bayer`: ordered dithering with the 8 × 8 Bayer matrix.
6. `halftone`: a clustered-dot screen at 45°, two dots per 8 × 8 tile, 5.7 dots apart. On a 203 dpi head that is 36 lines per inch.
7. `threshold`: black below mid-grey (luminance 128), with no dithering, for line art, text and other black-and-white images. Added 2026-12-19.

The comparison sheets that led here, with the blue-noise and electrostatic methods that were left out, are at `https://magritte.blue-sun.ts.net/previewer/2026-12-13/facsimile-dithers/` (tailnet only).

## Options

Two switches under the preview, each off for a new photo and each applying to the photo shown. They apply in this order.

1. `AUTO LEVELS`: luminance is stretched so the darkest 1% of pixels is black and the lightest 1% white, from an integer histogram.
2. `HIGH CONTRAST`: the cheap scanner of a 1990s fax. A smoothstep S-curve sends luminance below 64 to black and above 192 to white, leaving only the midtones to dither.

Left out, from the same list of fax effects: paper and ink tone (the paper is real), dropout streaks and skew (on a real print they read as a faulty printer), and a TO: field in the TTI line (a forms change, not a photo one).

## The payload

```html
<img src="photo:0" data-dither="atkinson" data-levels data-contrast>
```

Both sanitisers (`server/src/sanitize.ts` and `render.js`) keep `data-dither` when it names a method in `src/allow.json`'s `dither` list, and the two flags with empty values. Anything else on an `img` is removed as before.

## Changes

Standard mode (half the rows, printed twice) was removed on 2026-12-19, and Atkinson became the first method and the default. Photos now print the full width of the sheet. A fax that still carries `data-standard` is printed as if it did not; the sanitiser drops the attribute. A fax with `data-dither="dbs"` still prints as DBS.

## One implementation, three copies

`server/public/render/dither.js` is the reference. The apps port it for the preview: `ios/ShareUI/Dither.swift` and `android/app/src/main/java/com/artifact/facsimile/Dither.kt`. Given the same luminance, the three must give the same dots. `tools/dither-fixtures/dither.json` holds 84 cases (three inputs, seven methods, four combinations of options), luminance in and dots out, written by `server/scripts/dither-fixtures.mjs`; `npm run check` and both apps' unit tests compare against it.

What can still differ is the scaling. Each platform scales the photo with its own drawing code, so the preview and the print can disagree by a dot here and there. Photos print the full width of the sheet, with no side padding, so the preview is 384 dots wide, a 384-dot machine's whole width; a wider machine dithers at its own width.

## Order of release

The server's sanitiser removes attributes it does not know, so the server ships before an app that sends `data-dither`. A receiver whose app predates this plan ignores the attributes and prints Atkinson.
