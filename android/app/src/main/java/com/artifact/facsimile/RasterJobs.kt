package com.artifact.facsimile

import java.io.ByteArrayOutputStream

/**
 * Raster rows at another printer's width, and the ESC/POS jobs of the printers that take them: the
 * Phomemo M02 family and the NETUM NT-861. Sources in docs/plans/2026-12-13-phomemo-netum.md.
 */
object RasterJobs {
    /** GS v 0 blocks of at most 255 lines: the M02 caps the count at 0xFF; the NT-861 gets the same. */
    const val MAX_BLOCK_LINES = 255

    /** The Phomemo M02 header (vivier/phomemo-tools): reset, centre, Phomemo's `1F 11 02 04`. */
    val PHOMEMO_HEADER = bytes(0x1B, 0x40, 0x1B, 0x61, 0x01, 0x1F, 0x11, 0x02, 0x04)
    /** Print and feed 2 lines twice, then the four status queries the Phomemo app ends with. */
    val PHOMEMO_FOOTER = bytes(0x1B, 0x64, 0x02, 0x1B, 0x64, 0x02, 0x1F, 0x11, 0x08, 0x1F, 0x11, 0x0E, 0x1F, 0x11, 0x07, 0x1F, 0x11, 0x09)
    /** Generic ESC/POS with a cutter (the NT-861): reset; after, feed 3 lines, feed to the cutter, half cut. */
    val RECEIPT_HEADER = bytes(0x1B, 0x40)
    val RECEIPT_FOOTER = bytes(0x1B, 0x64, 0x03, 0x1D, 0x56, 0x42, 0x00)

    private val RASTER_PREFIX = bytes(0x1D, 0x76, 0x30, 0x00)

    private fun bytes(vararg b: Int) = ByteArray(b.size) { b[it].toByte() }

    /**
     * [rows] ([fromDots] wide, [height] high) scaled to [dots] wide, keeping aspect, nearest neighbour:
     * output dot x takes source dot x * fromDots / dots, row y source row y * fromDots / dots. The
     * height is height * dots / fromDots, rounded half up.
     */
    fun scale(rows: ByteArray, height: Int, dots: Int, fromDots: Int = PrinterRaster.WIDTH): Pair<ByteArray, Int> {
        if (dots == fromDots) return rows to height
        val inBytes = (fromDots + 7) / 8
        val outBytes = (dots + 7) / 8
        val outHeight = maxOf(1, (height * dots + fromDots / 2) / fromDots)
        val out = ByteArray(outBytes * outHeight)
        if (height <= 0) return out to outHeight
        val sources = IntArray(dots) { it * fromDots / dots }
        for (y in 0 until outHeight) {
            val line = minOf(height - 1, y * fromDots / dots) * inBytes
            for (x in 0 until dots) {
                val sx = sources[x]
                if (rows[line + sx / 8].toInt() and (0x80 ushr (sx % 8)) != 0) {
                    val i = y * outBytes + x / 8
                    out[i] = (out[i].toInt() or (0x80 ushr (x % 8))).toByte()
                }
            }
        }
        return out to outHeight
    }

    /** GS v 0 blocks for whole rows [rowBytes] wide. */
    fun raster(rows: ByteArray, rowBytes: Int, height: Int): ByteArray {
        val out = ByteArrayOutputStream(rows.size + (height / MAX_BLOCK_LINES + 1) * 8)
        var top = 0
        while (top < height) {
            val lines = minOf(MAX_BLOCK_LINES, height - top)
            out.write(RASTER_PREFIX)
            out.write(rowBytes and 0xFF); out.write(rowBytes shr 8)
            out.write(lines and 0xFF); out.write(lines shr 8)
            out.write(rows, top * rowBytes, lines * rowBytes)
            top += lines
        }
        return out.toByteArray()
    }

    /**
     * The ESC/POS job for [profile] from 384-dot fax rows: Phomemo's for the M02 family, generic
     * with a cut for the NT-861, scaled to the printer's width; the CTP500's for the CTP500 and P1.
     */
    fun buildJob(rows: ByteArray, height: Int, profile: PrinterProfile): ByteArray {
        if (!profile.escPosOnly) return EscPos.buildJob(rows, height)
        val (scaled, h) = scale(rows, height, profile.dots)
        val body = raster(scaled, profile.rowBytes, h)
        return when (profile) {
            PrinterProfile.NT861 -> RECEIPT_HEADER + body + RECEIPT_FOOTER
            else -> PHOMEMO_HEADER + body + PHOMEMO_FOOTER
        }
    }
}
