package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The FAX sheet draws its previews at the default machine's width ([PreviewDots]): a printer's
 * print dots, the machine's own width for ON SCREEN. The form, the heading, the gaps and the
 * photos all follow that width.
 */
class PreviewDotsTest {
    private val nt861 = SavedPrinter("10.0.5.40:9100", "NT-861", PrinterTransport.NETWORK, PrinterDialect.ESCPOS, profile = PrinterProfile.NT861)
    private val m02s = SavedPrinter("DC:0D:30:AA:01:05", "M02S", PrinterTransport.LE, PrinterDialect.ESCPOS)
    private val cat = SavedPrinter("DC:0D:30:AA:01:03", "Stone Printer", PrinterTransport.CLASSIC, PrinterDialect.CAT)
    private val m02ProCat = SavedPrinter("DC:0D:30:AA:01:04", "M02 Pro", PrinterTransport.LE, PrinterDialect.CAT)
    private val all = listOf(cat, nt861, m02s, m02ProCat)

    @Test fun aDefaultPrinterDrawsAtItsPrintDots() {
        assertEquals(576, PreviewDots.of(nt861.address, all, 384))
        assertEquals(512, PreviewDots.of(m02s.address, all, 384))
        assertEquals(384, PreviewDots.of(cat.address, all, 384))
        // The cat dialect takes 384 dots whatever the model.
        assertEquals(384, PreviewDots.of(m02ProCat.address, all, 384))
        // Addresses match as the printer book matches them.
        assertEquals(512, PreviewDots.of(m02s.address.lowercase(), all, 384))
    }

    @Test fun onScreenDrawsAtTheMachinesWidth() {
        assertEquals(384, PreviewDots.of(null, all, 384))
        assertEquals(384, PreviewDots.of(null, all, null))
        assertEquals(576, PreviewDots.of(null, all, 576))
        assertEquals(384, PreviewDots.of(null, all, 0))
    }

    @Test fun noPrintersOrAGoneDefaultDrawAtTheMachinesWidth() {
        assertEquals(384, PreviewDots.of(null, emptyList(), null))
        assertEquals(384, PreviewDots.of(nt861.address, emptyList(), 384))
        assertEquals(384, PreviewDots.of("AA:BB:CC:DD:EE:FF", all, 384))
    }

    @Test fun theSheetsMeasuresFollowItsWidth() {
        assertEquals(SheetFields.headingStyle, SheetFields.heading(384))
        assertEquals(12.0, SheetFields.headingGap(384), 0.0)
        assertEquals(20.0, SheetFields.photoGap(384), 0.0)

        val wide = SheetFields.heading(576)
        assertEquals(30.0, wide.size, 0.0)
        assertEquals(36.0, wide.line, 0.0)
        assertEquals(18.0, SheetFields.headingGap(576), 0.0)
        assertEquals(30.0, SheetFields.photoGap(576), 0.0)

        // 512 dots: 20 × 4/3 is not whole; the line and the gaps round to whole dots, as base.css.
        assertEquals(26.666, SheetFields.heading(512).size, 0.001)
        assertEquals(32.0, SheetFields.heading(512).line, 0.0)
        assertEquals(16.0, SheetFields.headingGap(512), 0.0)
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
