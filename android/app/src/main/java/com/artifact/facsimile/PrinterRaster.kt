package com.artifact.facsimile

/**
 * A picture as a receipt printer takes it: 384 dots a row, 48 bytes, MSB the
 * leftmost dot, 1 black. Pixels darker than the cutoff are black; anything
 * past 384 dots is cut off and a narrower picture is padded with white.
 */
object PrinterRaster {
    const val WIDTH = 384
    const val ROW_BYTES = WIDTH / 8

    /** Packs ARGB [pixels] ([width] x [height]) into rows. */
    fun pack(pixels: IntArray, width: Int, height: Int, cutoff: Int = 128): ByteArray {
        require(pixels.size >= width * height) { "pixels must be width * height" }
        val out = ByteArray(ROW_BYTES * height)
        val w = minOf(width, WIDTH)
        for (y in 0 until height) {
            val row = y * width
            for (x in 0 until w) {
                if (Threshold.grey(pixels[row + x]) < cutoff) {
                    val i = y * ROW_BYTES + (x shr 3)
                    out[i] = (out[i].toInt() or (0x80 ushr (x and 7))).toByte()
                }
            }
        }
        return out
    }
}
