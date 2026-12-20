# Photo crop

A sender picks each attached photo's ratio, zooms into it and moves it under a frame of that ratio, and the fax carries only what is inside the frame. Asked for in Discord (#a-facsimile, "add image ratio, zooming. And cropping").

## Where the crop happens

On the phone, before the photo leaves it. The JPEG sent is the cropped photo, scaled to 576 pixels wide at most as before. The payload, the server, the sanitisers and the renderer do not change, and a receiver on an older app prints the cropped photo with nothing to learn.

The crop is applied to every path a photo takes: the sheet's preview dots, the dither preview, the send, and a print on this phone (MYSELF).

## The ratios

In the order the crop screen offers them. The first is a new photo's.

1. `ORIGINAL`: the photo's own ratio. With zoom at 1 the photo is uncropped.
2. `1:1`
3. `4:3`: landscape
4. `3:4`: portrait
5. `16:9`
6. `9:16`

A photo prints the full width of the sheet, so the ratio sets how tall it prints: on a 384-dot machine a `1:1` photo is 384 dots tall and a `9:16` one 683.

## The crop

Stored with the photo as its ratio and a rectangle in the source photo, in fractions of its width and height (x, y, width, height, each 0 to 1). The rectangle always has the ratio's shape in pixels and lies inside the photo.

- Zoom 1 is the largest rectangle of the ratio that fits in the photo, centred. Zoom runs from 1 to 3; at 3 the rectangle is a third of that size.
- Changing the ratio keeps the rectangle's centre and zoom, then pulls it back inside the photo.
- `RESET` returns to `ORIGINAL` at zoom 1.

## The crop screen

Opened with `CROP` from the photo preview's toolbar, and from the sheet photo's menu (iOS context menu, Android long press) as `CROP`.

- The photo in colour, with the frame of the ratio over it and the outside dimmed.
- Pinch to zoom, drag to move the photo under the frame. The photo cannot be moved or zoomed out past the frame's edges.
- A row of the ratios under the photo, the one in use marked.
- `RESET` and `DONE` in the toolbar. `DONE` keeps the crop; the sheet and the dither preview redraw from it.

## Resolution

Today a photo is decoded at 576 pixels wide, the widest machine. Zoomed in 3 times that would leave 192 pixels to print 576 dots. The source is now decoded at 1728 pixels wide at most (576 × 3), and the crop is cut from it and scaled to 576 wide at most for the send. At 1728 × 2304 a portrait photo is 16 MB decoded; four are 64 MB, inside a share extension's memory.

## Not in this plan

- A free crop with drag handles. The ratios and zoom cover the asks; a free crop can come later as a seventh ratio.
- Rotation.
- Sending the crop as payload attributes for the receiver to apply. The receiver has no use for the pixels outside the frame.
