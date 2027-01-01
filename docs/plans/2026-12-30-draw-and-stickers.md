# Draw on a fax, and put stickers on it

The FAX view is full screen. A stylus draws on the sheet, and stickers go on it and can be moved. On SEND the view closes, the number is heard dialling, and the fax comes out of the slot in SENT.

## The payload, exactly

The drawing and the stickers go out as one picture, the layer:

- It is a PNG with a clear ground, uploaded as a photo, after the cover's own photos: with two photos it is `photo:2`.
- Its element is the last thing in the cover's `article`: `<img src="photo:2" data-layer="">`. It has no `data-dither` and no other flag.
- It is 1152 pixels wide, for the sheet's whole width, and starts at the top left corner of the cover's sheet. A pixel is square. It ends just under the last mark, on a multiple of 6 pixels so that it is whole dots at SD and HD, and is at most 20 widths tall.
- Ink is `#000` and whiteout `#fff`. A sticker is `#000`, `#555`, `#aaa` and `#fff`; what is outside it is clear.
- It counts towards the server's 8 photos and 2 MB a photo. The sheet still takes 4 photos of its own. Over an attached fax, a drawing takes one of the places the attached fax leaves.
- With a layer, an RE line or a message with nothing typed goes out as a word joiner (U+2060): `<h1>` where the form has an RE line or there is no form, and `<p>`. The lines are on the sheet while it is written, and the renderer leaves out empty ones, which would move what is under the marks up.
- With no marks there is no layer, and the payload is what it was before.

The renderer draws it over the sheet: a dot at least half covered is black or white, any other is left as the sheet has it. The grays are dithered then, with Bayer's 2x2 matrix on the sheet's own dots at SD and HD: light gray is one dot in four black, dark gray three, so a field of gray is even. Lines are not dithered. It moves nothing under it. A layer longer than the sheet lengthens the sheet. The first `data-layer` image of an article is used and any other is left out.

A renderer from before this prints the layer as a photo under the message. The apps and the Pi fetch the renderer from the server, so this has to be deployed before an app that draws is released.

An attached fax's own layer stays with it: `AttachedPayload` on both platforms keeps `data-layer`, after `data-levels` and `data-contrast`, as `server/src/sanitize.ts` writes it.

## In the apps

- Marks are kept in sheet widths from the sheet's top left corner, so they stay where they are when the form, the paper's size or SD and HD change. They stay over the same place on the sheet when typing moves what is under them.
- A stylus draws at once, anywhere on the sheet, with no mode to turn on. Fingers scroll, swipe between forms, tap fields and move stickers as before. Nothing drawn with a stylus scrolls the sheet.
- DRAW in the bar lets a finger draw too, for a phone with no stylus. While it is on, one finger draws and two scroll, and the bar shows PEN 1, PEN 2, WHITEOUT and UNDO, with DONE at the far right.
- There is no eraser in the bar. A stylus's own eraser end or button removes the stroke it touches, as does an Apple Pencil after a double tap set to switch to the eraser. It does not remove stickers.
- STICKERS in the bar opens the drawer, a system sheet over the lower part of the page that scrolling up takes to full height. A sticker held there lifts off, which hides the drawer, and is carried over the finger to where it is let go; let go off the page, it goes back and the drawer is shown again. Putting one on closes the drawer. One let go under a short sheet lengthens it, unless an attached fax follows. A tap puts one on the middle of what is showing. On the sheet, one finger moves it, two scale and turn it, and a tap selects it, with REMOVE on it. Stickers lie over the drawing, the last one touched on top.
- UNDO takes back the last change to the drawing or the stickers.
- There are two pens, one and two units of the 192-unit sheet wide: 2 and 4 dots at SD, 3 and 6 at HD. Each is put on whole HD dots, so a level line is as thick wherever it is. DRAW opens on the pen last chosen, and a stylus draws with it when DRAW is off.
- WHITEOUT is a white line four units wide, 8 dots at SD and 12 at HD. It covers the form, the text and the ink drawn before it, and is drawn over in turn. It does not cover stickers. A stylus's eraser and UNDO take it off, and what was under it is there again.
- Lines and stickers are shown in the dots they print in, SD or HD as the sheet's preview is, with a sticker's grays dithered as the renderer dithers them. The drawer shows the grays.
- An attached fax with no cover cannot be drawn on. ADD COVER first.
- DRAW's tools, UNDO and DONE are icons, so that they fit one row. A pen and whiteout are the line they draw, one, two and four wide, whiteout's in outline. VoiceOver and TalkBack read the names, in capitals as the rest of the bar.

## The sticker files

`stickers/` at the root of the repo is bundled by both apps at build time. It holds packs in the format Xcode has for Messages stickers, so one pack serves Messages and the fax:

- `<name>/Contents.json`: `{"stickers": [{"filename": "star.sticker"}]}`, in the order shown.
- `<name>/star.sticker/Contents.json`: `{"properties": {"accessibility-label": "Star", "filename": "star.png"}}`. The label is the name read out, in capitals here; without one it is the folder's name.
- The picture beside it, a PNG or a GIF with a clear ground, in up to four grays: 0, 85, 170 and 255. Others go to the nearest. An animated one is its first frame. An `.stickersequence` is not read.

The picture's own size is how wide it is put on: 3072 pixels are the sheet's width. `properties` can also have `"width"` and `"height"`, the picture's size in pixels, so that the drawer is laid out without opening every file. They are a hint and not part of Apple's format: Xcode 27.2 builds a pack with them without a warning, and leaves them out of what Messages gets. Without both, the file is opened for its size. They have to match the picture, which the tests check for the bundled pack. Pixel art is blown up in a pack; the apps find the block that is one pixel and go back to it, so it scales with nearest neighbour and stays sharp. The Magic Cap art is at 16, so one of its pixels is 2 dots at SD and 3 at HD.

The folders have no `.stickerpack` extension, because App Store Connect takes one for a bundle and refuses an app that has it without an `Info.plist`. `facsimile` is the public pack. The Magic Cap pack is in the private `arfct/magiccap`, because this repo is public. `scripts/fetch-stickers.sh` copies it as it is to `stickers/magiccap`, which is git-ignored, and `scripts/release.sh` runs it. A build with that folder shows it in place of the public one.

With no stickers in the list, STICKERS is not shown.

## Sending

- SEND closes the view at once. The number dialled sounds as the view closes, then the roll shows SENT with the fax coming out of the slot at the printer's pace. With reduced motion it is there at once.
- A fax that is not sent opens again as it was, marks included, with what went wrong.
- PRINT on this phone, and the share sheet of either platform, stay as they were: they show their own result.
