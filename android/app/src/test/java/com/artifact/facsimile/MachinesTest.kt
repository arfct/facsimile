package com.artifact.facsimile

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The machines in FAX NUMBER: the default, its migration, and ROTATE. */
class MachinesTest {
    private val netum = SavedPrinter("DC:0D:30:AA:01:02", "TM-m30III", PrinterTransport.LE, PrinterDialect.ESCPOS)
    private val stone = SavedPrinter("DC:0D:30:AA:01:03", "Stone Printer", PrinterTransport.CLASSIC, PrinterDialect.CAT, enabled = false)
    private val m02 = SavedPrinter("DC:0D:30:AA:01:04", "M02 Pro", PrinterTransport.LE)

    // The default.

    @Test fun aNewInstallDefaultsToOnScreen() {
        assertNull(PrinterBook.defaultOf(null, emptyList()))
        assertEquals("on-screen", PrinterBook.encodeDefault(null))
        assertNull(PrinterBook.defaultOf(PrinterBook.ON_SCREEN, listOf(netum)))
    }

    @Test fun migrationMakesTheFirstPrinterThatIsOnTheDefault() {
        // Nothing stored yet (from before machines): the first printer that is on.
        assertEquals(netum.address, PrinterBook.defaultOf(null, listOf(stone, netum, m02)))
        // None on: ON SCREEN.
        assertNull(PrinterBook.defaultOf(null, listOf(stone)))
    }

    @Test fun aStoredPrinterIsKeptAndAGoneOneFallsBackToOnScreen() {
        assertEquals(m02.address, PrinterBook.defaultOf(m02.address.lowercase(), listOf(netum, m02)))
        assertNull(PrinterBook.defaultOf("AA:AA:AA:AA:AA:AA", listOf(netum, m02)))
        assertEquals(m02.address, PrinterBook.encodeDefault(m02.address))
    }

    @Test fun theDefaultGetsEveryFaxAndOthersOnlyWhenOn() {
        val list = listOf(netum, stone, m02.copy(enabled = false))
        // ON SCREEN: just the printers that are on.
        assertEquals(listOf(netum), PrinterBook.receivers(list, null))
        // A printer that is off but the default still prints.
        assertEquals(listOf(netum, stone), PrinterBook.receivers(list, stone.address))
        assertTrue(PrinterBook.isDefault(stone, stone.address.lowercase()))
        assertFalse(PrinterBook.isDefault(stone, null))
    }

    @Test fun makingAPrinterTheDefaultTurnsItOn() {
        val list = PrinterBook.makeDefault(listOf(netum, stone), stone.address)
        assertTrue(list[1].enabled)
        assertEquals(listOf(netum, stone), PrinterBook.makeDefault(listOf(netum, stone), null))
    }

    @Test fun theRowSaysModelAndState() {
        assertEquals("M02 PRO, OFF", Machines.brief(m02.copy(enabled = false), PrinterStatus(), false, 0))
        assertTrue(Machines.brief(m02.copy(enabled = false), PrinterStatus(), true, 0).startsWith("M02 PRO, "))
        assertFalse(Machines.brief(m02.copy(enabled = false), PrinterStatus(), true, 0).endsWith("OFF"))
        assertTrue(Machines.brief(netum, PrinterStatus(), false, 2).endsWith("2 WAITING"))
    }

    // ROTATE.

    @Test fun rotateIsOnForTheM02FamilyAndTheNt861() {
        assertTrue(SavedPrinter("a", "M02 Pro", PrinterTransport.LE).rotate)
        assertTrue(SavedPrinter("a", "M02S", PrinterTransport.LE).rotate)
        assertTrue(SavedPrinter("a", "M02", PrinterTransport.LE).rotate)
        assertTrue(SavedPrinter("a", "NT-861", PrinterTransport.LE).rotate)
        assertTrue(SavedPrinter("a", "TM-m30III", PrinterTransport.LE).rotate)
        assertFalse(SavedPrinter("a", "Stone Printer", PrinterTransport.LE).rotate)
        assertFalse(SavedPrinter("a", "P1", PrinterTransport.LE).rotate)
    }

    @Test fun rotateRoundTripsAndDefaultsByModel() {
        val list = listOf(m02.copy(rotate = false), netum.copy(rotate = true))
        assertEquals(list, PrinterBook.decode(PrinterBook.encode(list)))
        val old = PrinterBook.decode("""[{"address":"aa","name":"M02 Pro"},{"address":"bb","name":"NT-861"}]""")
        assertTrue(old[0].rotate)
        assertTrue(old[1].rotate)
    }

    /** An NT-861 saved before CUT with ROTATE off turns it on; one saved since keeps what was chosen. */
    @Test fun anNt861SavedBeforeCutTakesTheNewRotate() {
        val old = PrinterBook.decode("""[{"address":"aa","name":"TM-m30III","profile":"NT861","rotate":false}]""").single()
        assertTrue(old.rotate)
        assertTrue(old.cut)
        assertFalse(old.beep)
        val kept = PrinterBook.decode("""[{"address":"aa","name":"TM-m30III","profile":"NT861","rotate":false,"cut":false,"beep":true}]""").single()
        assertFalse(kept.rotate)
        assertFalse(kept.cut)
        assertTrue(kept.beep)
    }

    @Test fun cutAndBeepRoundTripAndSurviveAddingAgain() {
        val a = netum.copy(cut = false, beep = true)
        assertEquals(listOf(a), PrinterBook.decode(PrinterBook.encode(listOf(a))))
        val again = PrinterBook.add(listOf(a), netum.copy(name = "TM-M30III"))
        assertFalse(again[0].cut)
        assertTrue(again[0].beep)
        assertTrue("CUT" in moreSettingsNote(PrinterProfile.NT861))
        assertTrue("STORE THEN PRINT" in moreSettingsNote(PrinterProfile.NT861))
        assertFalse("STORE THEN PRINT" in moreSettingsNote(PrinterProfile.ESCPOS80))
    }

    @Test fun addingTheSamePrinterAgainKeepsRotate() {
        val list = PrinterBook.add(listOf(m02.copy(rotate = false)), m02.copy(name = "M02 PRO"))
        assertFalse(list[0].rotate)
    }

    @Test fun rotatingWholeBytesIsByteExact() {
        // 2 bytes a row, 2 rows: 0x80 0x01 / 0x0F 0xF0 turns to 0x0F 0xF0 / 0x80 0x01.
        val rows = byteArrayOf(0x80.toByte(), 0x01, 0x0F, 0xF0.toByte())
        assertArrayEquals(byteArrayOf(0x0F, 0xF0.toByte(), 0x80.toByte(), 0x01), RasterJobs.rotate180(rows, 2, 2))
        // One dot top left lands bottom right.
        val dot = byteArrayOf(0x80.toByte(), 0, 0, 0, 0, 0)
        assertArrayEquals(byteArrayOf(0, 0, 0, 0, 0, 0x01), RasterJobs.rotate180(dot, 2, 3))
    }

    @Test fun rotatingWithPaddingKeepsThePaddingWhite() {
        // 12 dots in 2 bytes: dot 0 of row 0 goes to dot 11 of the last row.
        val rows = byteArrayOf(0x80.toByte(), 0, 0, 0)
        assertArrayEquals(byteArrayOf(0, 0, 0, 0x10), RasterJobs.rotate180(rows, 2, 2, dots = 12))
        // Dot 11 of row 0 goes to dot 0 of the last row.
        assertArrayEquals(byteArrayOf(0, 0, 0x80.toByte(), 0), RasterJobs.rotate180(byteArrayOf(0, 0x10, 0, 0), 2, 2, dots = 12))
    }

    @Test fun aRotatedCatJobIsTheJobOfTheRotatedRows() {
        val rows = ByteArray(PrinterRaster.ROW_BYTES * 3).also { it[0] = 0x80.toByte() }
        val turned = RasterJobs.rotate180(rows, PrinterRaster.ROW_BYTES, 3, PrinterRaster.WIDTH)
        assertEquals(0x01.toByte(), turned.last())
        assertArrayEquals(EscPos.buildJob(turned, 3), RasterJobs.buildJob(rows, 3, PrinterProfile.P1, rotate = true))
    }

    @Test fun rotatingTwiceIsTheSame() {
        val rows = ByteArray(72 * 5) { (it * 37 + 11).toByte() }
        assertArrayEquals(rows, RasterJobs.rotate180(RasterJobs.rotate180(rows, 72, 5), 72, 5))
    }

    @Test fun aRotatedJobIsTheJobOfTheRotatedImage() {
        val height = 40
        val rows = ByteArray(PrinterRaster.ROW_BYTES * height).also { it[0] = 0xC0.toByte(); it[it.size / 2 + 3] = 0x5A }
        for (profile in listOf(PrinterProfile.NT861, PrinterProfile.M02_PRO)) {
            for (bands in listOf(false, true)) {
                val (scaled, h) = RasterJobs.scale(rows, height, profile.dots)
                val expected = RasterJobs.buildJob(rows, height, profile, bands)
                val rotated = RasterJobs.buildJob(rows, height, profile, bands, rotate = true)
                assertEquals(expected.size, rotated.size)
                assertFalse(expected.contentEquals(rotated))
                // The whole image turned, then encoded (and banded) the same way.
                val image = RasterJobs.rotate180(scaled, profile.rowBytes, h, profile.dots)
                val plainOfRotated = RasterJobs.encode(image, h, profile, bands)
                assertArrayEquals(plainOfRotated, rotated)
            }
        }
    }
}
