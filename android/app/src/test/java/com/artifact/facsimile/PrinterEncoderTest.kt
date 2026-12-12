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
        assertEquals(7, fixtures.size)
    }

    @Test fun catJobsMatch() {
        for ((name, height) in fixtures) {
            assertSame("$name.cat", bytes("$name.cat"), CatProtocol.buildJob(bytes("$name.rows"), height))
        }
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
