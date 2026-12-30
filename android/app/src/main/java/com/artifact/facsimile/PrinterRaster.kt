package com.artifact.facsimile

/**
 * A picture as a receipt printer takes it: 384 dots a row (48 bytes) unless
 * packed for a wider printer, MSB the leftmost dot, 1 black. Pixels darker
 * than the cutoff are black; anything past the row is cut off and a narrower
 * picture is padded with white.
 */
object PrinterRaster {
    const val WIDTH = 384
    const val ROW_BYTES = WIDTH / 8

    /** Packs ARGB [pixels] ([width] x [height]) into rows [dots] wide. */
    fun pack(pixels: IntArray, width: Int, height: Int, cutoff: Int = 128, dots: Int = WIDTH): ByteArray {
        require(pixels.size >= width * height) { "pixels must be width * height" }
        val rowBytes = (dots + 7) / 8
        val out = ByteArray(rowBytes * height)
        val w = minOf(width, dots)
        for (y in 0 until height) {
            val row = y * width
            for (x in 0 until w) {
                if (Threshold.grey(pixels[row + x]) < cutoff) {
                    val i = y * rowBytes + (x shr 3)
                    out[i] = (out[i].toInt() or (0x80 ushr (x and 7))).toByte()
                }
            }
        }
        return out
    }

    /** A grey bitmap (the renderer's, one dot a pixel) packed into rows as wide: dark (below 128) is black. */
    fun pack(bitmap: Threshold.Bitmap): ByteArray {
        val rowBytes = (bitmap.width + 7) / 8
        val out = ByteArray(rowBytes * bitmap.height)
        for (y in 0 until bitmap.height) {
            for (x in 0 until bitmap.width) {
                if (bitmap.grey(x, y) < 128) {
                    val i = y * rowBytes + (x shr 3)
                    out[i] = (out[i].toInt() or (0x80 ushr (x and 7))).toByte()
                }
            }
        }
        return out
    }

    /** Packed [rows] as opaque ARGB pixels, one a dot. */
    fun unpack(rows: ByteArray, width: Int, height: Int): IntArray {
        val rowBytes = (width + 7) / 8
        return IntArray(width * height) { i ->
            val x = i % width
            val black = rows[i / width * rowBytes + (x shr 3)].toInt() and (0x80 ushr (x and 7)) != 0
            if (black) 0xFF000000.toInt() else -1
        }
    }
}
