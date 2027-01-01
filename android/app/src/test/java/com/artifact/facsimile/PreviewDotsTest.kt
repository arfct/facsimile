package com.artifact.facsimile

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The phone shows a sheet in SD, or in HD with HD PREVIEWS on ([PreviewDots]). The form, the
 * heading, the gaps and the photos all follow that width.
 */
class PreviewDotsTest {
    @Test fun sdUnlessHdIsOn() {
        assertEquals(384, PreviewDots.of(hd = false))
        assertEquals(576, PreviewDots.of(hd = true))
    }

    @Test fun packedRowsUnpack() {
        val pixels = IntArray(576 * 2) { -1 }
        for (i in listOf(0, 9, 575, 576 + 300)) pixels[i] = 0xFF000000.toInt()
        assertArrayEquals(pixels, PrinterRaster.unpack(PrinterRaster.pack(pixels, 576, 2, dots = 576), 576, 2))
    }

    @Test fun theSheetsMeasuresFollowItsWidth() {
        assertEquals(SheetFields.headingStyle, SheetFields.heading(384))
        assertEquals(20.0, SheetFields.headingGap(384), 0.0)
        assertEquals(20.0, SheetFields.photoGap(384), 0.0)

        val wide = SheetFields.heading(576)
        assertEquals(30.0, wide.size, 0.0)
        assertEquals(36.0, wide.line, 0.0)
        assertEquals(30.0, SheetFields.headingGap(576), 0.0)
        assertEquals(30.0, SheetFields.photoGap(576), 0.0)

        // 512 dots: 20 × 4/3 is not whole; the line and the gaps round to whole dots, as base.css.
        assertEquals(26.666, SheetFields.heading(512).size, 0.001)
        assertEquals(32.0, SheetFields.heading(512).line, 0.0)
        assertEquals(27.0, SheetFields.headingGap(512), 0.0)
        assertEquals(27.0, SheetFields.photoGap(512), 0.0)
    }

    @Test fun aPhotoIsDrawnAtTheSheetsWidth() {
        // A 576 by 432 photo (4:3), as ImageScaler leaves it.
        assertEquals(288, Dither.rows(576, 432, 384))
        assertEquals(432, Dither.rows(576, 432, 576))
        assertEquals(1, Dither.rows(576, 0, 576))

        // Dithered at 576, every row has 576 dots: 1.5 times the dots of 384 across the same paper.
        val gray = { w: Int, h: Int -> DoubleArray(w * h) { i -> (i % w) * 255.0 / w } }
        for (dots in listOf(384, 576)) {
            val h = Dither.rows(576, 432, dots)
            val out = Dither.dither(gray(dots, h), dots, h, Dither.Choice())
            assertEquals(dots * h, out.size)
            // A ramp left to right: about half the dots black.
            val black = out.count { it.toInt() != 0 }.toDouble() / out.size
            assertEquals(0.5, black, 0.05)
        }
    }

    @Test fun theBareSheetFollowsTheWidth() {
        val f = SheetFields.bare(576)
        assertEquals(576.0, f.width, 0.0)
        assertEquals(SheetFields.Box(12.0, 18.0, 552.0, 0.0), f.message!!.box)
        assertEquals(20, f.message.style.pixel)
        val narrow = SheetFields.bare(384)
        assertEquals(384.0, narrow.width, 0.0)
        assertEquals(SheetFields.Box(8.0, 12.0, 368.0, 0.0), narrow.message!!.box)
    }
}
