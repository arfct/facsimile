package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** PhotoCrop against docs/plans/2026-12-19-photo-crop.md. */
class PhotoCropTest {
    private val e = 1e-9

    /** The crop's rectangle in pixels of a [w] × [h] photo, width over height. */
    private fun aspect(c: PhotoCrop, w: Int, h: Int) = (c.w * w) / (c.h * h)

    private fun assertInside(c: PhotoCrop) {
        assertTrue("x ${c.x}", c.x >= -e)
        assertTrue("y ${c.y}", c.y >= -e)
        assertTrue("right ${c.x + c.w}", c.x + c.w <= 1 + e)
        assertTrue("bottom ${c.y + c.h}", c.y + c.h <= 1 + e)
    }

    @Test fun ratiosInOrder() {
        assertEquals(listOf("ORIGINAL", "1:1", "4:3", "3:4", "16:9", "9:16"), PhotoCrop.Ratio.entries.map { it.label })
        assertEquals(PhotoCrop.Ratio.ORIGINAL, PhotoCrop().ratio)
    }

    @Test fun newPhotoIsWhole() {
        val c = PhotoCrop()
        assertTrue(c.isWhole)
        assertEquals(1.0, c.zoom(1728, 1152), e)
        assertEquals(PhotoCrop.IntRect(0, 0, 1728, 1152), c.pixels(1728, 1152))
    }

    @Test fun originalAtZoomOneIsUncropped() {
        val c = PhotoCrop.centred(PhotoCrop.Ratio.ORIGINAL, 1.0, 1728, 2304)
        assertEquals(PhotoCrop(), c)
    }

    @Test fun zoomOneIsLargestFitCentred() {
        // A landscape 3:2 photo: 1:1 takes the full height, centred.
        val c = PhotoCrop.centred(PhotoCrop.Ratio.SQUARE, 1.0, 1500, 1000)
        assertEquals(1.0, c.h, e)
        assertEquals(1000.0 / 1500, c.w, e)
        assertEquals(0.5, c.centreX, e)
        assertEquals(PhotoCrop.IntRect(250, 0, 1250, 1000), c.pixels(1500, 1000))
        // 9:16 on the same photo is full height too; 16:9 is full width.
        val tall = PhotoCrop.centred(PhotoCrop.Ratio.TALL, 1.0, 1500, 1000)
        assertEquals(1.0, tall.h, e)
        val wide = PhotoCrop.centred(PhotoCrop.Ratio.WIDE, 1.0, 1500, 1000)
        assertEquals(1.0, wide.w, e)
        assertEquals((1500.0 * 9 / 16) / 1000, wide.h, e)
    }

    @Test fun everyRatioHasItsShapeInPixels() {
        for ((pw, ph) in listOf(1500 to 1000, 1000 to 1500, 1728 to 1728, 1728 to 400)) {
            for (r in PhotoCrop.Ratio.entries) {
                for (z in listOf(1.0, 1.7, 3.0)) {
                    val c = PhotoCrop.of(r, z, 0.9, 0.1, pw, ph)
                    assertEquals("$r $z ${pw}x$ph", r.aspect(pw, ph), aspect(c, pw, ph), 1e-6)
                    assertInside(c)
                    assertEquals(z, c.zoom(pw, ph), 1e-9)
                }
            }
        }
    }

    @Test fun zoomIsHeldBetweenOneAndThree() {
        val three = PhotoCrop.centred(PhotoCrop.Ratio.SQUARE, 3.0, 1200, 1200)
        assertEquals(1.0 / 3, three.w, e)
        assertEquals(1.0 / 3, three.x, e)
        assertEquals(3.0, PhotoCrop.centred(PhotoCrop.Ratio.SQUARE, 9.0, 1200, 1200).zoom(1200, 1200), e)
        assertEquals(1.0, PhotoCrop.centred(PhotoCrop.Ratio.SQUARE, 0.2, 1200, 1200).zoom(1200, 1200), e)
    }

    @Test fun zoomKeepsCentreAndStaysInside() {
        val c = PhotoCrop.of(PhotoCrop.Ratio.SQUARE, 3.0, 0.2, 0.3, 1200, 1200)
        assertEquals(0.2, c.centreX, e)
        assertEquals(0.3, c.centreY, e)
        // Zooming back out around a centre near the edge pulls the rectangle inside.
        val out = c.zoomed(1.5, 1200, 1200)
        assertInside(out)
        assertEquals(0.0, out.x, e)
        assertEquals(1.5, out.zoom(1200, 1200), e)
    }

    @Test fun moveStopsAtEdges() {
        val c = PhotoCrop.centred(PhotoCrop.Ratio.SQUARE, 2.0, 1000, 1000)
        assertEquals(0.0, c.moved(-5.0, 0.0).x, e)
        assertEquals(0.5, c.moved(5.0, 0.0).x, e)
        assertEquals(0.5, c.moved(0.0, 5.0).y, e)
        assertEquals(0.35, c.moved(0.1, 0.0).x, e)
        // At zoom 1 the whole height is used, so a 1:1 crop of a square cannot move.
        val whole = PhotoCrop.centred(PhotoCrop.Ratio.SQUARE, 1.0, 1000, 1000)
        assertEquals(whole, whole.moved(0.3, -0.3))
    }

    @Test fun changingRatioKeepsCentreAndZoom() {
        val c = PhotoCrop.of(PhotoCrop.Ratio.SQUARE, 2.0, 0.4, 0.45, 1600, 1200)
        val wide = c.withRatio(PhotoCrop.Ratio.WIDE, 1600, 1200)
        assertEquals(PhotoCrop.Ratio.WIDE, wide.ratio)
        assertEquals(2.0, wide.zoom(1600, 1200), e)
        assertEquals(c.centreX, wide.centreX, e)
        assertEquals(c.centreY, wide.centreY, e)
        assertEquals(16.0 / 9, aspect(wide, 1600, 1200), 1e-9)
    }

    @Test fun changingRatioPullsBackInside() {
        // A tall 9:16 crop at the left edge of a landscape photo; 16:9 is wider and is pulled right.
        val c = PhotoCrop.of(PhotoCrop.Ratio.TALL, 1.0, 0.0, 0.5, 1600, 1200)
        assertEquals(0.0, c.x, e)
        val wide = c.withRatio(PhotoCrop.Ratio.WIDE, 1600, 1200)
        assertInside(wide)
        assertEquals(0.0, wide.x, e)
        assertEquals(1.0, wide.w, e)
    }

    @Test fun resetIsOriginalAtZoomOne() {
        assertEquals(PhotoCrop.Ratio.ORIGINAL, PhotoCrop.WHOLE.ratio)
        assertTrue(PhotoCrop.WHOLE.isWhole)
    }

    @Test fun ratioByLabel() {
        assertEquals(PhotoCrop.Ratio.SQUARE, PhotoCrop.Ratio.of("1:1"))
        assertEquals(PhotoCrop.Ratio.ORIGINAL, PhotoCrop.Ratio.of("original"))
        assertEquals(PhotoCrop.Ratio.TALL, PhotoCrop.Ratio.of("9:16"))
        assertEquals(null, PhotoCrop.Ratio.of("2:1"))
    }

    @Test fun croppedPrintsAtMost576Wide() {
        // The plan: the source is decoded up to 1728 wide, cut, then scaled to 576 wide at most.
        assertEquals(1728, ImageScaler.MAX_SOURCE_WIDTH)
        val c = PhotoCrop.centred(PhotoCrop.Ratio.SQUARE, 3.0, 1728, 2304)
        val r = c.pixels(1728, 2304)
        assertEquals(576, r.width)
        assertEquals(576, r.height)
        assertEquals(576 to 576, ImageScaler.targetSize(r.width, r.height))
        val tall = PhotoCrop.centred(PhotoCrop.Ratio.TALL, 1.0, 1728, 2304).pixels(1728, 2304)
        assertEquals(576 to 1024, ImageScaler.targetSize(tall.width, tall.height))
    }
}
