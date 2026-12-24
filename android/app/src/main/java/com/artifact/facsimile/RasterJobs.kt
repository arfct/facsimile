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
    /** With CUT off: feed 7 lines, past the tear bar, and no cut. */
    val RECEIPT_FOOTER_NO_CUT = bytes(0x1B, 0x64, 0x07)
    /** ESC B n t: two beeps of 200 ms. Not Epson's: the buzzer command of Chinese ESC/POS firmware such as the NT-861's ZYWELL. */
    val BEEP = bytes(0x1B, 0x42, 0x02, 0x02)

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

    /**
     * [rows] ([rowBytes] a row, [height] rows, [dots] dots of each row used) turned 180°: the last
     * row first, each row right to left, so the fax comes out bottom first. Dot (x, y) moves to
     * (dots − 1 − x, height − 1 − y); padding bits past [dots] stay white.
     */
    fun rotate180(rows: ByteArray, rowBytes: Int, height: Int, dots: Int = rowBytes * 8): ByteArray {
        val out = ByteArray(rowBytes * height)
        if (dots == rowBytes * 8) {
            val n = rowBytes * height
            for (i in 0 until n) out[n - 1 - i] = (Integer.reverse(rows[i].toInt() and 0xFF) ushr 24).toByte()
            return out
        }
        for (y in 0 until height) {
            val from = y * rowBytes
            val to = (height - 1 - y) * rowBytes
            for (x in 0 until dots) {
                if (rows[from + x / 8].toInt() and (0x80 ushr (x % 8)) != 0) {
                    val tx = dots - 1 - x
                    out[to + tx / 8] = (out[to + tx / 8].toInt() or (0x80 ushr (tx % 8))).toByte()
                }
            }
        }
        return out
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
     * The most data stored in the printer before each print command: the most one GS ( L carries
     * (p ≤ 65,535, 10 of it parameters), so a fax prints in as few runs as the command allows. 16 KB
     * lurched over Bluetooth on the NT-861. docs/plans/2026-12-13-fast-multi-printer.md. At 576
     * dots that is 904 rows, 113 mm.
     */
    const val STORED_BAND_BYTES = 65_520

    /**
     * Rows in each GS 8 L block the TM-m30III stores whole before printing it. Measured 2026-12-20
     * on a TM-m30III (firmware 13.21 ESC/POS) over Wi-Fi at 3–10 KB/s with stalls of seconds: one
     * block of 2048 rows × 576 dots (147,456 bytes of data) then GS ( L fn 50 printed in one run;
     * GS v 0 lurched. 4096 rows (294,912 bytes) was accepted but not yet seen on paper: raise this to
     * 4096 once it is. Most faxes (about 2250 rows) go as 2 blocks. Same as iOS's
     * `RasterJobs.epsonStoredRows`. docs/plans/2026-12-18-epson-tm-m30iii.md.
     */
    const val EPSON_STORED_ROWS = 2048

    /** The most a GS 8 L block carries after its 7-byte head: 10 bytes of parameters and [EPSON_STORED_ROWS] rows of 576 dots. */
    const val LARGEST_STORED_BLOCK = 10 + EPSON_STORED_ROWS * 72

    /**
     * Sent first after an ESC/POS job was cut short (a disconnect or a stall part way): zero bytes
     * enough to fill out the largest stored image the app sends, a TM-m30III's GS 8 L block
     * ([LARGEST_STORED_BLOCK], 147,466 bytes; more than the NT-861's 65,535-byte GS ( L). An image
     * the printer was still taking is filled out with white rows, never printed, and cleared by the
     * job's ESC @; without it the printer would read the next job as the rest of the image. A zero
     * outside a command is NUL, which ESC/POS does nothing with. Same as iOS's
     * `RasterJobs.finishCutShort`.
     */
    val FINISH_CUT_SHORT = ByteArray(maxOf(0xFFFF, LARGEST_STORED_BLOCK))

    /** Rows in a stored band [rowBytes] wide: the most whole groups of 8 rows within [STORED_BAND_BYTES]. */
    fun bandRows(rowBytes: Int, bufferBytes: Int = STORED_BAND_BYTES): Int =
        maxOf(8, bufferBytes / rowBytes / 8 * 8)

    /** GS ( L fn 50: print the graphic stored in the print buffer. */
    val PRINT_STORED = bytes(0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32)

    /**
     * NULs between a stored band and its print command. The printer counts a band's bytes, so when
     * some are lost on the way it takes as many from what follows. Without these it took the 1D of
     * [PRINT_STORED], printed the rest as `(L02`, and never printed the band (NT-861, 2026-12-24).
     * Outside a command a NUL prints nothing. Two Low Energy writes and more. Same as iOS's
     * `RasterJobs.bandGuard`.
     */
    val BAND_GUARD = ByteArray(512)

    /**
     * Each band of [bandRows] rows stored whole in the print buffer (GS ( L fn 112: monochrome,
     * scale 1x1, colour 1), then printed (GS ( L fn 50), so the motor runs through it at full
     * speed however slowly the bytes come.
     *
     *     1D 28 4C pL pH 30 70 30 01 01 31 xL xH yL yH d...   p = 10 + bytes, x dots wide, y rows
     *     00 ...                                              [BAND_GUARD]
     *     1D 28 4C 02 00 30 32
     */
    fun storedBands(rows: ByteArray, rowBytes: Int, height: Int, bandRows: Int = bandRows(rowBytes)): ByteArray {
        val out = ByteArrayOutputStream(rows.size + (height / bandRows + 1) * (24 + BAND_GUARD.size))
        val dots = rowBytes * 8
        var top = 0
        while (top < height) {
            val lines = minOf(bandRows, height - top)
            val p = 10 + lines * rowBytes
            require(p <= 0xFFFF) { "band of $lines rows is too big for GS ( L" }
            out.write(bytes(0x1D, 0x28, 0x4C, p and 0xFF, p shr 8, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31,
                dots and 0xFF, dots shr 8, lines and 0xFF, lines shr 8))
            out.write(rows, top * rowBytes, lines * rowBytes)
            out.write(BAND_GUARD)
            out.write(PRINT_STORED)
            top += lines
        }
        return out.toByteArray()
    }

    /**
     * Each block of at most [blockRows] rows stored whole with GS 8 L fn 112 (as GS ( L fn 112, but
     * a 32-bit p), then printed with GS ( L fn 50: the TM-m30III, which prints a whole fax in a run
     * or two however slowly the bytes come.
     *
     *     1D 38 4C p1 p2 p3 p4 30 70 30 01 01 31 xL xH yL yH d...   p = 10 + bytes, little endian
     *     1D 28 4C 02 00 30 32
     */
    fun storedBlocks(rows: ByteArray, rowBytes: Int, height: Int, blockRows: Int = EPSON_STORED_ROWS): ByteArray {
        val out = ByteArrayOutputStream(rows.size + (height / blockRows + 1) * 24)
        val dots = rowBytes * 8
        var top = 0
        while (top < height) {
            val lines = minOf(blockRows, height - top)
            val p = 10 + lines * rowBytes
            out.write(bytes(0x1D, 0x38, 0x4C, p and 0xFF, (p shr 8) and 0xFF, (p shr 16) and 0xFF, (p ushr 24) and 0xFF,
                0x30, 0x70, 0x30, 0x01, 0x01, 0x31, dots and 0xFF, dots shr 8, lines and 0xFF, lines shr 8))
            out.write(rows, top * rowBytes, lines * rowBytes)
            out.write(PRINT_STORED)
            top += lines
        }
        return out.toByteArray()
    }

    /**
     * How the image goes: GS ( L stored bands (the NT-861), GS 8 L stored blocks (the TM-m30III),
     * or GS v 0 and the cat dialect ("legacy"). For the job log.
     */
    enum class Encoding(val label: String) { STORED_BANDS("stored-bands"), STORED_BLOCKS("stored-blocks"), LEGACY("legacy") }

    /** Stored for a printer that takes it with the switch on (blocks on the TM-m30III, bands on the NT-861), GS v 0 otherwise. */
    fun encodingFor(profile: PrinterProfile, storeBands: Boolean): Encoding = when {
        !storeBands || !profile.storesBands -> Encoding.LEGACY
        profile == PrinterProfile.TM_M30III -> Encoding.STORED_BLOCKS
        else -> Encoding.STORED_BANDS
    }

    /**
     * The ESC/POS job for [profile] from fax rows [fromDots] wide (384 unless drawn at the printer's
     * width, [PrintWidth]): Phomemo's for the M02 family, generic with a cut for the NT-861 and the
     * TM-m30III (which never beeps), scaled to the printer's width unless drawn at it; the CTP500's
     * for the CTP500 and P1, at 384.
     * With [storeBands] the NT-861's rows go as GS ( L stored bands, the TM-m30III's as GS 8 L stored
     * blocks. With [rotate] the image is turned 180° after scaling and before encoding (the whole
     * image, then the bands or blocks). [cut] and [beep]
     * end a receipt printer's job; other models ignore them.
     */
    fun buildJob(
        rows: ByteArray, height: Int, profile: PrinterProfile, storeBands: Boolean = false, rotate: Boolean = false,
        cut: Boolean = true, beep: Boolean = false, fromDots: Int = PrinterRaster.WIDTH,
    ): ByteArray {
        if (!profile.escPosOnly) {
            val (narrow, nh) = scale(rows, height, PrinterRaster.WIDTH, fromDots)
            return EscPos.buildJob(if (rotate) rotate180(narrow, PrinterRaster.ROW_BYTES, nh, PrinterRaster.WIDTH) else narrow, nh)
        }
        val (scaled, h) = scale(rows, height, profile.dots, fromDots)
        return encode(if (rotate) rotate180(scaled, profile.rowBytes, h, profile.dots) else scaled, h, profile, storeBands, cut, beep)
    }

    /** An image already [PrinterProfile.dots] wide (scaled, turned if asked) as the whole job. */
    fun encode(image: ByteArray, h: Int, profile: PrinterProfile, storeBands: Boolean = false, cut: Boolean = true, beep: Boolean = false): ByteArray {
        val body = when (encodingFor(profile, storeBands)) {
            Encoding.STORED_BANDS -> storedBands(image, profile.rowBytes, h)
            Encoding.STORED_BLOCKS -> storedBlocks(image, profile.rowBytes, h)
            Encoding.LEGACY -> raster(image, profile.rowBytes, h)
        }
        return when (profile) {
            PrinterProfile.NT861, PrinterProfile.TM_M30III, PrinterProfile.ESCPOS80 ->
                RECEIPT_HEADER + body + (if (cut) RECEIPT_FOOTER else RECEIPT_FOOTER_NO_CUT) + (if (beep && profile.beeps) BEEP else ByteArray(0))
            else -> PHOMEMO_HEADER + body + PHOMEMO_FOOTER
        }
    }
}
