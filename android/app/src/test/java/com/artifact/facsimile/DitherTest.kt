package com.artifact.facsimile

import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Dither.kt against server/public/render/dither.js: the luminance in and dots
 * out of tools/dither-fixtures/dither.json (server/scripts/dither-fixtures.mjs),
 * every method with and without levels, dot for dot.
 */
class DitherTest {
    private val fixtures: JSONObject by lazy {
        var d: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (d != null) {
            val candidate = File(d, "tools/dither-fixtures/dither.json")
            if (candidate.isFile) return@lazy JSONObject(candidate.readText())
            d = d.parentFile
        }
        error("tools/dither-fixtures not found above ${System.getProperty("user.dir")}")
    }

    /** Eight dots to a byte, the first in the high bit, rows padded to whole bytes, as hex. */
    private fun pack(dots: ByteArray, w: Int, h: Int): String {
        val row = (w + 7) / 8
        val bytes = ByteArray(row * h)
        for (y in 0 until h) {
            for (x in 0 until w) {
                if (dots[y * w + x].toInt() != 0) {
                    val b = y * row + (x shr 3)
                    bytes[b] = (bytes[b].toInt() or (0x80 shr (x and 7))).toByte()
                }
            }
        }
        return bytes.joinToString("") { "%02x".format(it.toInt() and 0xFF) }
    }

    @Test
    fun matchesTheRenderer() {
        val cases = fixtures.getJSONArray("cases")
        var checked = 0
        val failures = mutableListOf<String>()
        for (c in 0 until cases.length()) {
            val case = cases.getJSONObject(c)
            val w = case.getInt("width")
            val h = case.getInt("height")
            val json = case.getJSONArray("lum")
            val lum = DoubleArray(json.length()) { json.getDouble(it) }
            assertEquals(w * h, lum.size)
            val results = case.getJSONArray("results")
            for (r in 0 until results.length()) {
                val result = results.getJSONObject(r)
                val method = Dither.Method.fromWire(result.getString("method")) ?: error("unknown method ${result.getString("method")}")
                val levels = result.getBoolean("levels")
                val before = lum.copyOf()
                val got = pack(Dither.dither(lum, w, h, method, levels), w, h)
                assertArrayEquals("dither changed its input", before, lum, 0.0)
                if (got != result.getString("dots")) failures += "${case.getString("name")} ${method.wire}${if (levels) " with levels" else ""}"
                checked++
            }
        }
        assertTrue("differ from dither.js: $failures", failures.isEmpty())
        assertEquals(30, checked)
    }

    @Test
    fun methodsInTheRenderersOrder() {
        assertEquals(listOf("dbs", "floyd-steinberg", "atkinson", "bayer", "halftone"), Dither.Method.entries.map { it.wire })
        assertEquals(listOf("DBS", "FLOYD–STEINBERG", "ATKINSON", "BAYER", "HALFTONE"), Dither.Method.entries.map { it.label })
        assertEquals(Dither.Method.DBS, Dither.Choice().method)
        assertEquals(false, Dither.Choice().levels)
    }

    @Test
    fun luminanceIsTheRenderers() {
        assertEquals(255.0, Dither.luminance(0xFFFFFFFF.toInt()), 1e-9)
        assertEquals(0.0, Dither.luminance(0xFF000000.toInt()), 0.0)
        assertEquals(0.2126 * 10 + 0.7152 * 20 + 0.0722 * 30, Dither.luminance(0xFF0A141E.toInt()), 0.0)
    }

    @Test
    fun whiteStaysWhiteAndBlackStaysBlack() {
        for (method in Dither.Method.entries) {
            assertTrue(method.wire, Dither.dither(DoubleArray(256) { 255.0 }, 16, 16, method, false).all { it.toInt() == 0 })
            assertTrue(method.wire, Dither.dither(DoubleArray(256) { 0.0 }, 16, 16, method, false).all { it.toInt() == 1 })
        }
    }
}
