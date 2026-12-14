package com.artifact.facsimile

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Stored bands, write pacing and the job line: docs/plans/2026-12-13-fast-multi-printer.md. */
class FastPrintingTest {
    private fun bytes(vararg b: Int) = ByteArray(b.size) { b[it].toByte() }

    // Stored bands

    @Test fun bandRowsFitTheBuffer() {
        assertEquals(16_384, RasterJobs.STORED_BAND_BYTES)
        assertEquals(224, RasterJobs.bandRows(72))
        assertEquals(256, RasterJobs.bandRows(64))
        assertEquals(336, RasterJobs.bandRows(48))
        assertTrue(RasterJobs.bandRows(72) * 72 <= RasterJobs.STORED_BAND_BYTES)
        // Never fewer than 8 rows.
        assertEquals(8, RasterJobs.bandRows(72, bufferBytes = 100))
    }

    /** Three 16-dot rows in bands of two: store 2 rows, print, store 1 row, print. */
    @Test fun storedBandsAreByteExact() {
        val rows = bytes(0xFF, 0x00, 0x80, 0x01, 0xAA, 0x55)
        val expected =
            bytes(0x1D, 0x28, 0x4C, 0x0E, 0x00, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x10, 0x00, 0x02, 0x00) +
                bytes(0xFF, 0x00, 0x80, 0x01) +
                bytes(0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32) +
                bytes(0x1D, 0x28, 0x4C, 0x0C, 0x00, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x10, 0x00, 0x01, 0x00) +
                bytes(0xAA, 0x55) +
                bytes(0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32)
        assertArrayEquals(expected, RasterJobs.storedBands(rows, rowBytes = 2, height = 3, bandRows = 2))
    }

    /** A full 576-dot band: p = 10 + 224 × 72 = 16,138 = 0x3F0A; x = 576 = 0x0240; y = 224 = 0xE0. */
    @Test fun aFullNt861BandHeader() {
        val job = RasterJobs.storedBands(ByteArray(72 * 300), rowBytes = 72, height = 300)
        assertArrayEquals(bytes(0x1D, 0x28, 0x4C, 0x0A, 0x3F, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, 0xE0, 0x00), job.copyOfRange(0, 15))
        val second = 15 + 224 * 72 + 7
        assertArrayEquals(RasterJobs.PRINT_STORED, job.copyOfRange(second - 7, second))
        // 76 rows left: p = 10 + 76 × 72 = 5,482 = 0x156A.
        assertArrayEquals(bytes(0x1D, 0x28, 0x4C, 0x6A, 0x15, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, 0x4C, 0x00), job.copyOfRange(second, second + 15))
        assertEquals(2 * (15 + 7) + 300 * 72, job.size)
    }

    /** The NT-861's job with stored bands: reset, the scaled rows as one band, then feed and cut. */
    @Test fun nt861JobWithStoredBands() {
        val corners = ByteArray(96).also { it[0] = 0x80.toByte(); it[95] = 0x01 }
        val top = bytes(0xC0) + ByteArray(71)
        val bottom = ByteArray(71) + bytes(0x01)
        val p = 10 + 3 * 72
        val expected = bytes(0x1B, 0x40) +
            bytes(0x1D, 0x28, 0x4C, p and 0xFF, p shr 8, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, 0x03, 0x00) +
            top + top + bottom +
            bytes(0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32) +
            bytes(0x1B, 0x64, 0x03, 0x1D, 0x56, 0x42, 0x00)
        assertArrayEquals(expected, RasterJobs.buildJob(corners, 2, PrinterProfile.NT861, storeBands = true))
    }

    @Test fun storedBandsOnlyWhereTheModelTakesThem() {
        assertEquals(RasterJobs.Encoding.STORED_BANDS, RasterJobs.encodingFor(PrinterProfile.NT861, true))
        assertEquals(RasterJobs.Encoding.LEGACY, RasterJobs.encodingFor(PrinterProfile.NT861, false))
        for (p in listOf(PrinterProfile.M02, PrinterProfile.M02S, PrinterProfile.M02_PRO, PrinterProfile.CTP500, PrinterProfile.P1)) {
            assertEquals(p.name, RasterJobs.Encoding.LEGACY, RasterJobs.encodingFor(p, true))
        }
        // The M02 ignores the switch: GS v 0, as before.
        val rows = ByteArray(96)
        assertArrayEquals(RasterJobs.buildJob(rows, 2, PrinterProfile.M02), RasterJobs.buildJob(rows, 2, PrinterProfile.M02, storeBands = true))
        assertTrue(SavedPrinter("a", "TM-m30III", PrinterTransport.LE).storeBands)
        assertFalse(SavedPrinter("a", "M02", PrinterTransport.LE).storeBands)
    }

    // Pacing

    @Test fun theNt861OnHisPhoneGoesFast() {
        // 2AF1, properties 12 (write and write without response), MTU 185.
        val p = WritePacing.le(PrinterProfile.NT861, 185, writeNoResponse = true, writeAcked = true, escPosLink = true)
        assertEquals(WritePacing(WritePacing.Mode.FAST, 182, 0), p)
    }

    @Test fun escPosOnlyPrintersWithoutWriteNoResponseAreAcknowledgedWithNoPause() {
        assertEquals(
            WritePacing(WritePacing.Mode.ACKNOWLEDGED, 244, 0),
            WritePacing.le(PrinterProfile.M02, 247, writeNoResponse = false, writeAcked = true, escPosLink = true),
        )
    }

    @Test fun theCtp500AndP1KeepTheirPaces() {
        // Cat dialect on AE01: write without response, 8 ms apart.
        assertEquals(WritePacing(WritePacing.Mode.PACED, 244, 8), WritePacing.le(PrinterProfile.CTP500, 247, true, false, false))
        // A CTP500 found on an ESC/POS-only service: acknowledged, 8 ms apart, as before.
        assertEquals(WritePacing(WritePacing.Mode.ACKNOWLEDGED, 182, 8), WritePacing.le(PrinterProfile.CTP500, 185, true, true, true))
        // P1: at most 180 bytes, 4 ms apart.
        assertEquals(WritePacing(WritePacing.Mode.PACED, 180, 4), WritePacing.le(PrinterProfile.P1, 247, true, false, false))
        assertEquals(WritePacing(WritePacing.Mode.PACED, 20, 8), WritePacing.le(PrinterProfile.CTP500, 23, true, false, false))
        // RFCOMM.
        assertEquals(WritePacing(WritePacing.Mode.PACED, EscPos.CHUNK_SIZE, EscPos.CHUNK_DELAY_MS), WritePacing.rfcomm(PrinterProfile.CTP500))
        assertEquals(WritePacing(WritePacing.Mode.PACED, 180, 4), WritePacing.rfcomm(PrinterProfile.P1))
        assertEquals(WritePacing(WritePacing.Mode.FAST, 1024, 0), WritePacing.rfcomm(PrinterProfile.M02_PRO))
    }

    @Test fun xonXoffTheLastWins() {
        assertNull(xonXoff(bytes(0x00, 0x12)))
        assertEquals(true, xonXoff(bytes(0x13)))
        assertEquals(false, xonXoff(bytes(0x13, 0x11)))
        assertEquals(true, xonXoff(bytes(0x11, 0x00, 0x13)))
        assertTrue(PrinterProfile.NT861.xonXoff)
        assertFalse(PrinterProfile.M02.xonXoff)
    }

    @Test fun theJobLine() {
        assertEquals(
            "Job NT-861: 162345 bytes, 2250 rows, stored-bands, fast writes, 4.02 s, 40.4 KB/s",
            jobLine("NT-861", 162_345, 2250, "stored-bands", "fast writes", 4_020),
        )
        assertEquals("Job X: 0 bytes, 0 rows, legacy, paced writes, 0.00 s, 0.0 KB/s", jobLine("X", 0, 0, "legacy", "paced writes", 0))
    }
}
