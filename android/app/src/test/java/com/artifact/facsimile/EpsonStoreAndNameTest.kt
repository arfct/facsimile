package com.artifact.facsimile

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The TM-m30III's name on the network, STORE THEN PRINT on by default, and its whole-fax GS 8 L
 * blocks. docs/plans/2026-12-18-epson-tm-m30iii.md.
 */
class EpsonStoreAndNameTest {
    private val epson = PrinterProfile.TM_M30III

    private fun net(profile: PrinterProfile, name: String = NetPrinter.nameFor(profile)) =
        SavedPrinter("10.0.5.185:9100", name, PrinterTransport.NETWORK, PrinterDialect.ESCPOS, profile = profile)

    @Test fun aNetworkPrinterShowsItsModel() {
        // Saved as `TM-M30III`, which read as a Bluetooth name is the NETUM's.
        assertEquals("EPSON TM-M30III", net(epson).displayName)
        assertEquals("NETUM NT-861", net(PrinterProfile.NT861).displayName)
        assertEquals("ESC/POS PRINTER", net(PrinterProfile.ESCPOS80).displayName)
        // An entry saved before this build, read back.
        val saved = PrinterBook.decode("""[{"address":"10.0.5.185:9100","name":"TM-M30III","transport":"NETWORK","dialect":"ESCPOS","profile":"TM_M30III"}]""").single()
        assertEquals("EPSON TM-M30III", saved.displayName)
        // Bluetooth names keep their rules.
        assertEquals("NETUM NT-861", SavedPrinter("a", "TM-m30III", PrinterTransport.LE).displayName)
        assertEquals("EPSON TM-M30III", SavedPrinter("a", "TM-m30III_A1B2C3", PrinterTransport.CLASSIC).displayName)
        assertEquals("EPSON TM-M30III", SavedPrinter("a", "TM-m30III", PrinterTransport.LE, profile = epson).displayName)
        assertEquals("PHOMEMO M02 PRO", SavedPrinter("a", "M02 Pro", PrinterTransport.LE).displayName)
        assertEquals("Stone Printer", SavedPrinter("a", "Stone Printer", PrinterTransport.LE).displayName)
    }

    @Test fun storeThenPrintStartsOnForTheEpson() {
        assertTrue(epson.storesBandsByDefault)
        assertTrue(PrinterProfile.NT861.storesBandsByDefault)
        for (p in listOf(PrinterProfile.M02, PrinterProfile.M02S, PrinterProfile.M02_PRO, PrinterProfile.CTP500, PrinterProfile.P1, PrinterProfile.ESCPOS80)) {
            assertFalse(p.name, p.storesBandsByDefault)
        }
        assertTrue(net(epson).storeBands)
        assertFalse(net(epson).storeBandsSet)
    }

    @Test fun savedEpsonsTurnOn() {
        // Saved before `storeBandsSet` on the old default (off): on, as asked.
        val old = PrinterBook.decode("""[{"address":"10.0.5.185:9100","name":"TM-M30III","transport":"NETWORK","profile":"TM_M30III","storeBands":false}]""").single()
        assertTrue(old.storeBands)
        assertFalse(old.storeBandsSet)
        // An NT-861 saved off before then was switched off by hand: kept.
        val nt = PrinterBook.decode("""[{"address":"aa","name":"NT-861","profile":"NT861","storeBands":false}]""").single()
        assertFalse(nt.storeBands)
        assertTrue(nt.storeBandsSet)
        // Switched off by hand since: kept, and round trips.
        val off = net(epson).copy(storeBands = false, storeBandsSet = true)
        assertEquals(listOf(off), PrinterBook.decode(PrinterBook.encode(listOf(off))))
        // Saved since, never set by hand: as saved.
        val unset = PrinterBook.decode("""[{"address":"aa","name":"TM-M30III","transport":"NETWORK","profile":"TM_M30III","storeBands":true,"storeBandsSet":false}]""").single()
        assertTrue(unset.storeBands)
        assertFalse(unset.storeBandsSet)
        // Adding again keeps it.
        assertTrue(PrinterBook.add(listOf(off), net(epson)).single().storeBandsSet)
    }

    @Test fun aNetworkEpsonSavedAsTheNetumIsReidentified() {
        val old = net(PrinterProfile.NT861).copy(rotate = false, cut = false, enabled = false)
        val now = PrinterBook.reidentify(old, "EPSON", "TM-m30III")!!
        assertEquals(epson, now.profile)
        assertEquals("TM-M30III", now.name)
        assertEquals("EPSON TM-M30III", now.displayName)
        assertFalse(now.rotate)
        assertFalse(now.cut)
        assertFalse(now.enabled)
        assertEquals(old.address, now.address)
        assertTrue(now.storeBands)
        // STORE THEN PRINT set by hand stays.
        assertFalse(PrinterBook.reidentify(old.copy(storeBands = false, storeBandsSet = true), "EPSON", "TM-m30III")!!.storeBands)
        // A generic entry becomes the Epson; an Epson entry that answers ZYWELL becomes the NT-861.
        assertEquals(epson, PrinterBook.reidentify(net(PrinterProfile.ESCPOS80), "EPSON", "TM-m30III-H")!!.profile)
        val nt = PrinterBook.reidentify(net(epson), "ZYWELL", "P80-Serials")!!
        assertEquals(PrinterProfile.NT861, nt.profile)
        assertEquals("NT-861", nt.name)
        // Nothing to change: the same model, no answer, another maker, or Bluetooth.
        assertNull(PrinterBook.reidentify(net(epson), "EPSON", "TM-m30III"))
        assertNull(PrinterBook.reidentify(net(PrinterProfile.NT861), null, null))
        assertNull(PrinterBook.reidentify(net(PrinterProfile.NT861), "EPSON", "TM-T20"))
        assertNull(PrinterBook.reidentify(SavedPrinter("aa", "TM-m30III", PrinterTransport.LE), "EPSON", "TM-m30III"))
    }

    @Test fun gs8lBlockBytes() {
        // 16 dots (2 bytes a row), 3 rows: p = 10 + 6.
        val rows = byteArrayOf(1, 2, 3, 4, 5, 6)
        val expected = byteArrayOf(0x1D, 0x38, 0x4C, 16, 0, 0, 0, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 16, 0, 3, 0) +
            rows + byteArrayOf(0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32)
        assertArrayEquals(expected, RasterJobs.storedBlocks(rows, 2, 3))
        // A full block: p = 10 + 2048 × 72 = 147,466 = 0x00024010.
        val full = RasterJobs.storedBlocks(ByteArray(72 * 2048), 72, 2048)
        assertEquals(listOf<Byte>(0x1D, 0x38, 0x4C, 0x0A, 0x40, 0x02, 0x00), full.take(7))
        assertEquals(17 + 72 * 2048 + 7, full.size)
    }

    @Test fun theEpsonJobSplitsAtEpsonStoredRows() {
        assertEquals(2048, RasterJobs.EPSON_STORED_ROWS)
        val h = 2250
        val image = ByteArray(72 * h) { (it % 251).toByte() }
        val job = RasterJobs.encode(image, h, epson, storeBands = true)
        val first = 2048
        val second = h - first
        val expected = RasterJobs.RECEIPT_HEADER +
            block(image.copyOfRange(0, 72 * first), first) +
            block(image.copyOfRange(72 * first, 72 * h), second) +
            RasterJobs.RECEIPT_FOOTER
        assertArrayEquals(expected, job)
        assertEquals(2, job.count(byteArrayOf(0x1D, 0x38, 0x4C)))
        assertEquals(0, job.count(byteArrayOf(0x1D, 0x76, 0x30)))
        // Turned 180° whole before it is split: the first block starts with the last row, reversed.
        val turned = RasterJobs.buildJob(image, h, epson, storeBands = true, rotate = true, fromDots = 576)
        assertArrayEquals(RasterJobs.encode(RasterJobs.rotate180(image, 72, h, 576), h, epson, storeBands = true), turned)
        // No cut: the other footer.
        assertTrue(RasterJobs.encode(image, h, epson, storeBands = true, cut = false).takeLast(3).toByteArray().contentEquals(RasterJobs.RECEIPT_FOOTER_NO_CUT))
    }

    @Test fun theNetumKeepsGsLBandsAndTheRestGsV0() {
        val h = 2250
        val image = ByteArray(72 * h)
        val nt = RasterJobs.encode(image, h, PrinterProfile.NT861, storeBands = true)
        assertEquals(0, nt.count(byteArrayOf(0x1D, 0x38, 0x4C)))
        // 904 + 904 + 442 rows: three GS ( L fn 112 and three fn 50.
        assertEquals(6, nt.count(byteArrayOf(0x1D, 0x28, 0x4C)))
        assertEquals(3, nt.count(RasterJobs.PRINT_STORED))
        assertEquals(904, RasterJobs.bandRows(72))
        for (p in listOf(PrinterProfile.M02, PrinterProfile.M02S, PrinterProfile.M02_PRO, PrinterProfile.ESCPOS80)) {
            val job = RasterJobs.buildJob(ByteArray(p.rowBytes * 300), 300, p, storeBands = true, fromDots = p.dots)
            assertEquals(p.name, 0, job.count(byteArrayOf(0x1D, 0x38, 0x4C)))
            assertEquals(p.name, 0, job.count(byteArrayOf(0x1D, 0x28, 0x4C)))
            assertEquals(p.name, 2, job.count(byteArrayOf(0x1D, 0x76, 0x30)))
        }
        for (p in listOf(PrinterProfile.CTP500, PrinterProfile.P1)) {
            assertEquals(RasterJobs.Encoding.LEGACY, RasterJobs.encodingFor(p, true))
        }
    }

    /** GS 8 L of 2048 rows printed garbage on the NT-861 (2026-12-20): it and the generic profile never get it. */
    @Test fun theNetumAndGenericNeverGetGs8L() {
        val gs8l = byteArrayOf(0x1D, 0x38, 0x4C)
        for (h in listOf(1, 128, 904, 2048, 2250, 4100)) {
            for (p in listOf(PrinterProfile.NT861, PrinterProfile.ESCPOS80)) {
                for (store in listOf(true, false)) for (rotate in listOf(true, false)) for (cut in listOf(true, false)) {
                    val job = RasterJobs.buildJob(ByteArray(72 * h) { 0x38 }, h, p, storeBands = store, rotate = rotate, cut = cut, fromDots = 576)
                    assertEquals("$p $h", 0, job.count(gs8l))
                }
            }
        }
        assertEquals(RasterJobs.Encoding.STORED_BANDS, RasterJobs.encodingFor(PrinterProfile.NT861, true))
        assertEquals(RasterJobs.Encoding.LEGACY, RasterJobs.encodingFor(PrinterProfile.ESCPOS80, true))
    }

    private fun block(data: ByteArray, lines: Int): ByteArray {
        val p = 10 + data.size
        return byteArrayOf(0x1D, 0x38, 0x4C, (p and 0xFF).toByte(), (p shr 8 and 0xFF).toByte(), (p shr 16 and 0xFF).toByte(), (p ushr 24).toByte(),
            0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, (lines and 0xFF).toByte(), (lines shr 8).toByte()) +
            data + RasterJobs.PRINT_STORED
    }

    private fun ByteArray.count(s: ByteArray): Int =
        (0..size - s.size).count { i -> s.indices.all { this[i + it] == s[it] } }
}
