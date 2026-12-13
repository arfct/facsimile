package com.artifact.facsimile

/**
 * The page a CrossPoint e-reader shows as its sleep screen
 * (docs/plans/2026-12-13-crosspoint.md, decision 2): the top of the fax,
 * rendered 480 dots wide, on a 480×800 sheet, as a 1-bit BMP.
 */
object ReaderPage {
    /** The X4 panel in portrait. */
    const val WIDTH = 480
    const val HEIGHT = 800

    /** File header (14) + BITMAPINFOHEADER (40) + two palette entries (8). */
    const val HEADER_BYTES = 62

    /** Bytes in one row of 1-bit pixels, padded to four bytes. */
    fun rowBytes(width: Int): Int = (width + 31) / 32 * 4

    /**
     * [fax] on a [WIDTH]×[HEIGHT] sheet: its first [HEIGHT] rows if taller,
     * else at the top on white. A fax narrower than [WIDTH] sits at the left
     * on white; a wider one is cut at the right.
     */
    fun compose(fax: Threshold.Bitmap): Threshold.Bitmap {
        val out = ByteArray(WIDTH * HEIGHT) { 255.toByte() }
        val w = minOf(fax.width, WIDTH)
        val h = minOf(fax.height, HEIGHT)
        for (y in 0 until h) System.arraycopy(fax.pixels, y * fax.width, out, y * WIDTH, w)
        return Threshold.Bitmap(WIDTH, HEIGHT, out)
    }

    /**
     * An uncompressed (BI_RGB) 1-bit BMP of [page]: rows bottom-up, each
     * padded to four bytes; palette index 0 black, 1 white. A pixel at or
     * above [cutoff] is white. 480×800 makes 48,062 bytes.
     */
    fun bmp(page: Threshold.Bitmap, cutoff: Int = 128): ByteArray {
        val stride = rowBytes(page.width)
        val imageBytes = stride * page.height
        val out = ByteArray(HEADER_BYTES + imageBytes)
        fun u16(at: Int, v: Int) {
            out[at] = v.toByte()
            out[at + 1] = (v ushr 8).toByte()
        }
        fun u32(at: Int, v: Int) {
            u16(at, v)
            u16(at + 2, v ushr 16)
        }
        // BITMAPFILEHEADER
        out[0] = 'B'.code.toByte()
        out[1] = 'M'.code.toByte()
        u32(2, out.size)
        u32(10, HEADER_BYTES) // pixel data offset
        // BITMAPINFOHEADER
        u32(14, 40)
        u32(18, page.width)
        u32(22, page.height) // positive: bottom-up
        u16(26, 1) // planes
        u16(28, 1) // bits per pixel
        u32(30, 0) // BI_RGB
        u32(34, imageBytes)
        u32(38, 2835) // 72 dpi, in pixels per metre
        u32(42, 2835)
        u32(46, 2) // colours used
        u32(50, 2) // colours important
        // Palette: 0 black, 1 white (B, G, R, reserved).
        u32(54, 0x00000000)
        u32(58, 0x00FFFFFF)
        for (y in 0 until page.height) {
            val row = HEADER_BYTES + (page.height - 1 - y) * stride
            for (x in 0 until page.width) {
                if (page.grey(x, y) >= cutoff) {
                    val i = row + (x ushr 3)
                    out[i] = (out[i].toInt() or (0x80 ushr (x and 7))).toByte()
                }
            }
        }
        return out
    }

    /** [fax] as the reader's page, ready to upload. */
    fun encode(fax: Threshold.Bitmap): ByteArray = bmp(compose(fax))

    /**
     * The plugin's config.json, flat. CrossPoint inserts each value raw into
     * `{cfg.KEY}`, so only `"` and `\` are escaped, never `/` as
     * org.json would.
     */
    fun configJson(server: String, token: String): String {
        fun q(s: String) = "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"") + "\""
        return "{\n  \"server\": ${q(server)},\n  \"token\": ${q(token)}\n}\n"
    }

    /** The reader's host from what was typed: no scheme, no path, lower case. Null when blank. */
    fun host(raw: String): String? {
        val h = raw.trim().substringAfter("://").substringBefore('/').trim().lowercase()
        return h.ifEmpty { null }
    }
}
