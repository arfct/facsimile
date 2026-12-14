package com.artifact.facsimile

import org.junit.Assert.assertEquals
import org.junit.Test

class ReaderPageTest {
    private fun u16(b: ByteArray, at: Int) = (b[at].toInt() and 0xFF) or ((b[at + 1].toInt() and 0xFF) shl 8)
    private fun u32(b: ByteArray, at: Int) = u16(b, at) or (u16(b, at + 2) shl 16)

    /** The palette index (0 black, 1 white) of pixel x, y (y from the top) in a bottom-up 1-bit BMP. */
    private fun pixel(b: ByteArray, x: Int, y: Int): Int {
        val width = u32(b, 18)
        val height = u32(b, 22)
        val stride = (width + 31) / 32 * 4
        val byte = b[u32(b, 10) + (height - 1 - y) * stride + x / 8].toInt() and 0xFF
        return byte shr (7 - x % 8) and 1
    }

    private fun white(width: Int, height: Int) = Threshold.Bitmap(width, height, ByteArray(width * height) { 255.toByte() })

    @Test
    fun sizeAndHeader() {
        val b = ReaderPage.encode(white(480, 300))
        assertEquals(48_062, b.size)
        assertEquals('B'.code, b[0].toInt())
        assertEquals('M'.code, b[1].toInt())
        assertEquals(48_062, u32(b, 2))
        assertEquals(62, u32(b, 10))
        assertEquals(40, u32(b, 14))
        assertEquals(480, u32(b, 18))
        assertEquals(800, u32(b, 22))
        assertEquals(1, u16(b, 26))
        assertEquals(1, u16(b, 28))
        assertEquals(0, u32(b, 30))
        assertEquals(48_000, u32(b, 34))
        assertEquals(2, u32(b, 46))
        assertEquals(0x00000000, u32(b, 54))
        assertEquals(0x00FFFFFF, u32(b, 58))
    }

    @Test
    fun knownPixels() {
        val fax = white(480, 300)
        fax.pixels[0] = 0 // top left
        fax.pixels[10 * 480 + 37] = 0
        val b = ReaderPage.encode(fax)
        assertEquals(0, pixel(b, 0, 0))
        assertEquals(1, pixel(b, 1, 0))
        assertEquals(0, pixel(b, 37, 10))
        assertEquals(1, pixel(b, 38, 10))
        // Top-left black lands in the last row of the file (bottom-up): its first byte is 0x7F.
        assertEquals(0x7F, b[62 + 799 * 60].toInt() and 0xFF)
        // Below a short fax is white.
        assertEquals(1, pixel(b, 0, 799))
        assertEquals(0xFF, b[62].toInt() and 0xFF)
    }

    @Test
    fun tallFaxIsCroppedToTop() {
        val fax = Threshold.Bitmap(480, 1000, ByteArray(480 * 1000))
        for (i in 800 * 480 until fax.pixels.size) fax.pixels[i] = 255.toByte()
        val b = ReaderPage.encode(fax)
        assertEquals(48_062, b.size)
        assertEquals(0, pixel(b, 0, 0))
        assertEquals(0, pixel(b, 479, 799))
    }

    @Test
    fun configJsonKeepsSlashes() {
        val text = ReaderPage.configJson("https://facsimile.fyi", "rd_abc")
        assertEquals("{\n  \"server\": \"https://facsimile.fyi\",\n  \"token\": \"rd_abc\"\n}\n", text)
        val o = org.json.JSONObject(text)
        assertEquals("https://facsimile.fyi", o.getString("server"))
        assertEquals("rd_abc", o.getString("token"))
    }

    @Test
    fun hostFromTyping() {
        assertEquals("crosspoint.local", ReaderPage.host(" http://CrossPoint.local/ "))
        assertEquals("crosspoint.local", ReaderPage.host("crosspoint.local"))
        assertEquals(null, ReaderPage.host("  "))
        assertEquals("10.0.5.219", ReaderPage.host("http://10.0.5.219/"))
        assertEquals("10.0.5.219:8080", ReaderPage.host("10.0.5.219:8080"))
    }

    @Test
    fun narrowFaxSitsLeftOnWhite() {
        val fax = Threshold.Bitmap(384, 10, ByteArray(384 * 10))
        val b = ReaderPage.encode(fax)
        assertEquals(0, pixel(b, 383, 9))
        assertEquals(1, pixel(b, 384, 0))
        assertEquals(1, pixel(b, 0, 10))
    }
}
