package com.artifact.facsimile

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Phomemo M02 and NETUM NT-861 jobs, byte for byte, from docs/plans/2026-12-13-phomemo-netum.md. */
class RasterJobsTest {
    private fun bytes(vararg b: Int) = ByteArray(b.size) { b[it].toByte() }
    private fun zeros(n: Int) = ByteArray(n)

    /** Two 384-dot rows: the leftmost dot of the first, the rightmost of the second. */
    private val corners = ByteArray(96).also { it[0] = 0x80.toByte(); it[95] = 0x01 }

    @Test fun m02JobIsPhomemoFramedRaster() {
        val expected = bytes(0x1B, 0x40, 0x1B, 0x61, 0x01, 0x1F, 0x11, 0x02, 0x04, 0x1D, 0x76, 0x30, 0x00, 0x30, 0x00, 0x02, 0x00) +
            bytes(0x80) + zeros(47) + zeros(47) + bytes(0x01) +
            bytes(0x1B, 0x64, 0x02, 0x1B, 0x64, 0x02, 0x1F, 0x11, 0x08, 0x1F, 0x11, 0x0E, 0x1F, 0x11, 0x07, 0x1F, 0x11, 0x09)
        assertArrayEquals(expected, RasterJobs.buildJob(corners, 2, PrinterProfile.M02))
    }

    /** 576 dots: scaled by 1.5 to three rows of 72 bytes, then fed and cut. */
    @Test fun nt861JobIsScaledAndCut() {
        val top = bytes(0xC0) + zeros(71)
        val bottom = zeros(71) + bytes(0x01)
        val expected = bytes(0x1B, 0x40, 0x1D, 0x76, 0x30, 0x00, 0x48, 0x00, 0x03, 0x00) + top + top + bottom +
            bytes(0x1B, 0x64, 0x03, 0x1D, 0x56, 0x42, 0x00)
        assertArrayEquals(expected, RasterJobs.buildJob(corners, 2, PrinterProfile.NT861))
    }

    @Test fun blocksAreAtMost255Lines() {
        val job = RasterJobs.buildJob(ByteArray(48 * 256), 256, PrinterProfile.M02)
        assertEquals(9 + 8 + 48 * 255 + 8 + 48 + 18, job.size)
        assertArrayEquals(bytes(0x1D, 0x76, 0x30, 0x00, 0x30, 0x00, 0xFF, 0x00), job.copyOfRange(9, 17))
        val second = 17 + 48 * 255
        assertArrayEquals(bytes(0x1D, 0x76, 0x30, 0x00, 0x30, 0x00, 0x01, 0x00), job.copyOfRange(second, second + 8))
    }

    @Test fun scalingKeepsAspect() {
        val (same, h) = RasterJobs.scale(corners, 2, 384)
        assertArrayEquals(corners, same); assertEquals(2, h)
        val (wide, wh) = RasterJobs.scale(corners, 2, 512)
        assertEquals(3, wh); assertEquals(64 * 3, wide.size)
        val (narrow, nh) = RasterJobs.scale(corners, 2, 192)
        assertEquals(1, nh)
        assertArrayEquals(bytes(0x80) + zeros(23), narrow)
    }

    @Test fun ctp500AndP1KeepTheReferenceEscPos() {
        assertArrayEquals(EscPos.buildJob(corners, 2), RasterJobs.buildJob(corners, 2, PrinterProfile.CTP500))
        assertArrayEquals(EscPos.buildJob(corners, 2), RasterJobs.buildJob(corners, 2, PrinterProfile.P1))
    }

    @Test fun profilesFromNames() {
        assertEquals(PrinterProfile.M02, PrinterProfile.forName("M02"))
        assertEquals(PrinterProfile.M02, PrinterProfile.forName("Mr.in_M02"))
        assertEquals(PrinterProfile.M02, PrinterProfile.forName("T02"))
        assertEquals(PrinterProfile.M02S, PrinterProfile.forName("M02S"))
        assertEquals(PrinterProfile.M02_PRO, PrinterProfile.forName("M02 Pro"))
        assertEquals(PrinterProfile.NT861, PrinterProfile.forName("NT-861"))
        assertEquals(PrinterProfile.NT861, PrinterProfile.forName("NETUM NT-H861"))
        assertEquals(PrinterProfile.NT861, PrinterProfile.forName("TM-m30III"))
        assertEquals(PrinterProfile.CTP500, PrinterProfile.forName("Stone Printer"))
        assertEquals(PrinterProfile.P1, PrinterProfile.forName("P1-85F9"))
        assertEquals(listOf(384, 512, 576, 576), listOf(PrinterProfile.M02, PrinterProfile.M02S, PrinterProfile.M02_PRO, PrinterProfile.NT861).map { it.dots })
        assertEquals(listOf(PrinterProfile.M02, PrinterProfile.M02S, PrinterProfile.M02_PRO, PrinterProfile.NT861, PrinterProfile.TM_M30III, PrinterProfile.ESCPOS80), PrinterProfile.entries.filter { it.escPosOnly })
        assertTrue(looksLikePrinter("M02"))
        assertTrue(looksLikePrinter("TM-m30III"))
        assertFalse(looksLikePrinter("AirPods"))
    }

    @Test
    fun matchesNameTheModel() {
        val cases = listOf(
            Triple("P1-85F9", false, PrinterMatch.Rank.MODEL to "P1"),
            Triple("M02S", false, PrinterMatch.Rank.MODEL to "M02S"),
            Triple("Phomemo M02 Pro", false, PrinterMatch.Rank.MODEL to "M02 PRO"),
            Triple("T02", false, PrinterMatch.Rank.MODEL to "M02"),
            Triple("TM-m30III", false, PrinterMatch.Rank.MODEL to "NT-861"),
            Triple("CTP-500", false, PrinterMatch.Rank.MODEL to "CTP500"),
            Triple("Stone Printer", false, PrinterMatch.Rank.MODEL to "CTP500"),
            Triple("GB03", true, PrinterMatch.Rank.SERVICE to "PRINTS AS CTP500"),
            Triple(null, true, PrinterMatch.Rank.SERVICE to "PRINTS AS CTP500"),
            Triple("YHK-1234", false, PrinterMatch.Rank.NAME to "PRINTS AS CTP500"),
            Triple("AiPrint-1A2B", false, PrinterMatch.Rank.NAME to "PRINTS AS CTP500"),
            Triple("AirPods", false, PrinterMatch.Rank.OTHER to null),
            Triple(null, false, PrinterMatch.Rank.OTHER to null),
        )
        for ((name, service, want) in cases) {
            val m = PrinterMatch.of(name, service)
            assertEquals(name, want.first, m.rank)
            assertEquals(name, want.second, m.caption)
        }
    }

    @Test
    fun likelyPrintersListFirst() {
        fun found(name: String, service: Boolean = false) = FoundDevice(name, name, PrinterTransport.LE, PrinterMatch.of(name, service))
        val list = listOf(found("AirPods"), found("Mini Printer"), found("Stone Printer"), found("Apple TV"), found("GB03", true), found("CTP500"), found("M02 Pro"))
        assertEquals(
            listOf("CTP500", "M02 Pro", "Stone Printer", "GB03", "Mini Printer", "AirPods", "Apple TV"),
            list.sortedWith(PrinterMatch.ORDER).map { it.name },
        )
    }
}
