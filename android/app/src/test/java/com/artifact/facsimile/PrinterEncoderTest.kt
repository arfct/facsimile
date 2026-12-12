package com.artifact.facsimile

import org.json.JSONArray
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The encoders against the bytes CTP500-Print-Server's own encoders write for
 * the same rows (tools/printer-fixtures.py), byte for byte.
 */
class PrinterEncoderTest {
    private val dir: File by lazy {
        var d: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (d != null) {
            val candidate = File(d, "tools/printer-fixtures")
            if (File(candidate, "fixtures.json").isFile) return@lazy candidate
            d = d.parentFile
        }
        error("tools/printer-fixtures not found above ${System.getProperty("user.dir")}")
    }

    private val fixtures: List<Pair<String, Int>> by lazy {
        val a = JSONArray(File(dir, "fixtures.json").readText())
        (0 until a.length()).map { a.getJSONObject(it).let { o -> o.getString("name") to o.getInt("height") } }
    }

    private fun bytes(name: String) = File(dir, name).readBytes()

    private fun assertSame(name: String, expected: ByteArray, actual: ByteArray) {
        val first = (0 until minOf(expected.size, actual.size)).firstOrNull { expected[it] != actual[it] }
        assertTrue(
            "$name: ${actual.size} bytes, expected ${expected.size}; first difference at ${first ?: minOf(expected.size, actual.size)}",
            expected.contentEquals(actual),
        )
    }

    @Test fun fixturesAreThere() {
        assertEquals(8, fixtures.size)
        assertTrue(fixtures.any { it.first == "rle48" })
    }

    @Test fun catJobsMatch() {
        for ((name, height) in fixtures) {
            assertSame("$name.cat", bytes("$name.cat"), CatProtocol.buildJob(bytes("$name.rows"), height))
        }
    }

    @Test fun p1JobsMatch() {
        for ((name, height) in fixtures) {
            assertSame("$name.p1", bytes("$name.p1"), CatProtocol.buildJob(bytes("$name.rows"), height, PrinterProfile.P1))
        }
    }

    @Test fun rle48IsBfOnTheCtp500AndA2OnTheP1() {
        val rows = bytes("rle48.rows")
        val cat = CatProtocol.parsePackets(CatProtocol.buildJob(rows, 1, PrinterProfile.CTP500))
        val p1 = CatProtocol.parsePackets(CatProtocol.buildJob(rows, 1, PrinterProfile.P1))
        assertEquals(48, cat.first { it.cmd == 0xBF }.payload.size)
        assertTrue(p1.none { it.cmd == 0xBF })
        assertEquals(1, p1.count { it.cmd == 0xA2 })
    }

    @Test fun p1JobLayout() {
        val cmds = CatProtocol.parsePackets(CatProtocol.buildJob(bytes("long.rows"), 300, PrinterProfile.P1)).map { it.cmd }
        assertEquals(listOf(0xA8, 0xAF, 0xBE, 0xBD), cmds.take(4))
        assertEquals(listOf(0xA1, 0xA8, 0xA3), cmds.takeLast(3))
        assertEquals(1, cmds.count { it == 0xBD })
        assertEquals(0, cmds.count { it == 0xA4 })
        assertEquals(300, cmds.count { it == 0xA2 || it == 0xBF })
    }

    @Test fun profileByName() {
        assertEquals(PrinterProfile.P1, PrinterProfile.forName("P1-85F9"))
        assertEquals(PrinterProfile.P1, PrinterProfile.forName("p1-85f9"))
        assertEquals(PrinterProfile.CTP500, PrinterProfile.forName("CTP500"))
        assertEquals(PrinterProfile.CTP500, PrinterProfile.forName("MP1-85F9"))
        assertEquals(PrinterProfile.CTP500, PrinterProfile.forName(null))
        assertEquals("P1", PrinterProfile.P1.label)
        assertEquals("CTP500", PrinterProfile.CTP500.label)
    }

    @Test fun escPosJobsMatch() {
        for ((name, height) in fixtures) {
            assertSame("$name.escpos", bytes("$name.escpos"), EscPos.buildJob(bytes("$name.rows"), height))
        }
    }

    @Test fun stateRequestMatches() {
        assertArrayEquals(bytes("state-request.cat"), CatProtocol.stateRequest())
    }

    @Test fun crc8() {
        assertEquals(0, CatProtocol.crc8(byteArrayOf()))
        assertEquals(0x07, CatProtocol.crc8(byteArrayOf(1)))
        // CRC-8/SMBUS check value.
        assertEquals(0xF4, CatProtocol.crc8("123456789".toByteArray()))
    }

    /** The CRC vectors in Dan's P1 notes: payload -> CRC. */
    @Test fun crc8P1Vectors() {
        val vectors = mapOf(
            "00" to 0x00, "0100" to 0x15, "3000" to 0xF9, "4800" to 0xF3, "6000" to 0xF5,
            "000926" to 0x4F, "a00003332e302e343900" to 0x5E,
        )
        for ((hex, crc) in vectors) {
            val payload = ByteArray(hex.length / 2) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
            assertEquals(hex, crc, CatProtocol.crc8(payload))
        }
    }

    @Test fun parsesPacketsAmongGarbage() {
        val reply = CatProtocol.packet(0xA3, byteArrayOf(0x00, 0x0C, 0x28))
        val stream = byteArrayOf(0x51, 0x00, 0x7F) + reply + byteArrayOf(0x51, 0x78, 0x01)
        val packets = CatProtocol.parsePackets(stream)
        assertEquals(1, packets.size)
        assertEquals(0xA3, packets[0].cmd)
        assertArrayEquals(byteArrayOf(0x00, 0x0C, 0x28), packets[0].payload)
        assertTrue(CatProtocol.isStateReply(stream))
        assertEquals(0, CatProtocol.stateFlags(stream))
        // A bad CRC is not a packet.
        val bad = reply.copyOf().also { it[it.size - 2] = (it[it.size - 2] + 1).toByte() }
        assertFalse(CatProtocol.isStateReply(bad))
    }

    @Test fun flowControl() {
        val pause = CatProtocol.packet(0xAE, byteArrayOf(0x10))
        val resume = CatProtocol.packet(0xAE, byteArrayOf(0x00))
        assertNull(CatProtocol.flowSignal(byteArrayOf()))
        assertEquals(true, CatProtocol.flowSignal(pause))
        assertEquals(false, CatProtocol.flowSignal(pause + resume))
        assertEquals(true, CatProtocol.flowSignal(resume + pause))
    }

    @Test fun packsMsbLeftBlackIsOne() {
        val black = 0xFF000000.toInt()
        val white = 0xFFFFFFFF.toInt()
        val width = 400
        val pixels = IntArray(width * 2) { white }
        pixels[0] = black // row 0, leftmost dot
        pixels[9] = black // row 0, dot 9
        pixels[width + 383] = black // row 1, rightmost dot
        pixels[width + 390] = black // past 384: cut off
        pixels[1] = 0x00000000 // transparent is white
        pixels[2] = 0xFF7F7F7F.toInt() // darker than the cutoff
        val rows = PrinterRaster.pack(pixels, width, 2)
        assertEquals(96, rows.size)
        assertEquals(0xA0, rows[0].toInt() and 0xFF)
        assertEquals(0x40, rows[1].toInt() and 0xFF)
        assertEquals(0x01, rows[48 + 47].toInt() and 0xFF)
        assertEquals(4, rows.sumOf { Integer.bitCount(it.toInt() and 0xFF) })
    }

    @Test fun narrowPicturesArePaddedWithWhite() {
        val rows = PrinterRaster.pack(IntArray(8) { 0xFF000000.toInt() }, 8, 1)
        assertEquals(48, rows.size)
        assertEquals(0xFF, rows[0].toInt() and 0xFF)
        assertTrue(rows.drop(1).all { it.toInt() == 0 })
    }
}
