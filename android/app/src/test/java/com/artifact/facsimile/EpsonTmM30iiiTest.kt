package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Epson TM-m30III as its own printer. docs/plans/2026-12-18-epson-tm-m30iii.md. */
class EpsonTmM30iiiTest {
    private val p = PrinterProfile.TM_M30III

    @Test fun theProfile() {
        assertEquals("TM-M30III", p.label)
        assertEquals(576, p.dots)
        assertTrue(p.escPosOnly)
        assertTrue(p.isReceipt)
        assertFalse(p.beeps)
        assertTrue(p.storesBands)
        assertFalse(p.storesBandsByDefault)
        assertTrue(p.rotatesByDefault)
        assertFalse(p.xonXoff)
        assertTrue(PrinterProfile.NT861.beeps)
        assertTrue(PrinterProfile.ESCPOS80.beeps)
    }

    @Test fun bluetoothNames() {
        assertEquals(PrinterProfile.NT861, PrinterProfile.forName("TM-m30III"))
        assertEquals("NETUM NT-861", PrinterProfile.modelName("TM-m30III"))
        assertEquals(PrinterProfile.TM_M30III, PrinterProfile.forName("TM-m30III_A1B2C3"))
        assertEquals(PrinterProfile.TM_M30III, PrinterProfile.forName("TM-m30III-H_A1B2C3"))
        assertEquals("EPSON TM-M30III", PrinterProfile.modelName("TM-m30III_A1B2C3"))
        assertEquals("EPSON TM-M30III", SavedPrinter("a", "TM-m30III_A1B2C3", PrinterTransport.CLASSIC).displayName)
        assertTrue(looksLikePrinter("TM-m30III_A1B2C3"))
        // The Low Energy side needs Epson's SDK: not listed.
        assertFalse(looksLikePrinter("TM-m30III_A1B2C3-L"))
        assertFalse(looksLikePrinter("TM-m30III-H_A1B2C3-L"))
        assertNull(PrinterProfile.modelName("TM-m30III_A1B2C3-L"))
        assertEquals(PrinterMatch.Rank.OTHER, PrinterMatch.of("TM-m30III_A1B2C3-L", false).rank)
        assertEquals(PrinterMatch(PrinterMatch.Rank.MODEL, PrinterProfile.TM_M30III), PrinterMatch.of("TM-m30III_A1B2C3", false))
        // Nothing after the underscore is not a serial.
        assertEquals(PrinterProfile.NT861, PrinterProfile.forName("TM-m30III_"))
    }

    @Test fun cutOnBeepSetNeverBeeps() {
        val rows = ByteArray(PrinterRaster.ROW_BYTES * 4) { 0x55 }
        val job = RasterJobs.buildJob(rows, 4, p, cut = true, beep = true)
        assertFalse(job.containsSequence(byteArrayOf(0x1B, 0x42)))
        assertTrue(job.takeLast(7).toByteArray().contentEquals(byteArrayOf(0x1B, 0x64, 0x03, 0x1D, 0x56, 0x42, 0x00)))
        // GS v 0 unless STORE THEN PRINT is on.
        assertEquals(listOf<Byte>(0x1B, 0x40, 0x1D, 0x76, 0x30), job.take(5))
        assertEquals(listOf<Byte>(0x1B, 0x40, 0x1D, 0x28, 0x4C), RasterJobs.buildJob(rows, 4, p, storeBands = true).take(5))
        // The NT-861 still beeps.
        val nt = RasterJobs.buildJob(rows, 4, PrinterProfile.NT861, beep = true)
        assertTrue(nt.containsSequence(byteArrayOf(0x1B, 0x42)))
    }

    @Test fun savedDefaultsAndSettings() {
        val s = SavedPrinter("00:11:22:33:44:55", "TM-m30III_A1B2C3", PrinterTransport.CLASSIC, PrinterDialect.ESCPOS)
        assertEquals(p, s.profile)
        assertTrue(s.cut)
        assertFalse(s.storeBands)
        assertTrue(s.rotate)
        val decoded = PrinterBook.decode("""[{"address":"aa","name":"TM-m30III_A1B2C3","beep":true}]""").single()
        assertEquals(p, decoded.profile)
        assertFalse(decoded.storeBands)
        assertFalse(RasterJobs.buildJob(ByteArray(48), 1, decoded.profile, decoded.storeBands, decoded.rotate, decoded.cut, decoded.beep).containsSequence(byteArrayOf(0x1B, 0x42)))
        val note = moreSettingsNote(p)
        assertTrue("CUT" in note)
        assertFalse("BEEP" in note)
        assertTrue("STORE THEN PRINT" in note)
        assertTrue("BEEP" in moreSettingsNote(PrinterProfile.NT861))
    }

    @Test fun savedProfilesAreKept() {
        // A Bluetooth Epson saved as the NT-861 before this profile keeps it, and on adding again.
        val old = PrinterBook.decode("""[{"address":"aa","name":"TM-m30III_A1B2C3","profile":"NT861"}]""").single()
        assertEquals(PrinterProfile.NT861, old.profile)
        val again = PrinterBook.add(listOf(old), SavedPrinter("aa", "TM-m30III_A1B2C3", PrinterTransport.CLASSIC))
        assertEquals(PrinterProfile.NT861, again.single().profile)
        // A network printer saved as ESC/POS 80MM keeps it when added again.
        val net = SavedPrinter("10.0.5.40:9100", "ESC/POS PRINTER", PrinterTransport.NETWORK, PrinterDialect.ESCPOS, profile = PrinterProfile.ESCPOS80)
        val readded = PrinterBook.add(listOf(net), SavedPrinter("10.0.5.40:9100", "TM-M30III", PrinterTransport.NETWORK, PrinterDialect.ESCPOS, profile = p))
        assertEquals(PrinterProfile.ESCPOS80, readded.single().profile)
    }

    private fun ByteArray.containsSequence(s: ByteArray): Boolean =
        (0..size - s.size).any { i -> s.indices.all { this[i + it] == s[it] } }
}
