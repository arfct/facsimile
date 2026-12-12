/*
 * Ported from CTP500-Print-Server's ctp500/protocol.py
 * (https://github.com/jamesccupps/CTP500-Print-Server).
 *
 * MIT License
 *
 * Copyright (c) 2026 James Cupps
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */
package com.artifact.facsimile

import java.io.ByteArrayOutputStream

/**
 * The CTP500's ESC/POS dialect (InstaPrint/CorePrint units), over Bluetooth
 * Classic RFCOMM:
 *
 *     1B 40                      reset
 *     1D 49 F0 nn                darkness
 *     1D 76 30 00 xL xH yL yH .. raster, 48 bytes a row, MSB = leftmost dot
 *     0A                         feed one line
 *
 * Job layout as protocol.build_job, darkness "normal".
 */
object EscPos {
    /** Lines per GS v 0 block, small enough for the printer's buffer. */
    const val MAX_BLOCK_LINES = 256
    const val DARKNESS = 15
    const val FEED_LINES = 4

    /** RFCOMM pacing: 180-byte chunks, 10 ms apart. */
    const val CHUNK_SIZE = 180
    const val CHUNK_DELAY_MS = 10L

    fun buildJob(rows: ByteArray, height: Int, feedLines: Int = FEED_LINES): ByteArray {
        val rb = PrinterRaster.ROW_BYTES
        require(rows.size == rb * height) { "expected ${rb * height} bytes for $height rows, got ${rows.size}" }
        val out = ByteArrayOutputStream(rows.size + 64)
        out.write(byteArrayOf(0x1B, 0x40))
        out.write(byteArrayOf(0x1D, 0x49, 0xF0.toByte(), DARKNESS.toByte()))
        var top = 0
        while (top < height) {
            val lines = minOf(MAX_BLOCK_LINES, height - top)
            out.write(byteArrayOf(0x1D, 0x76, 0x30, 0x00, (rb and 0xFF).toByte(), (rb shr 8).toByte(), (lines and 0xFF).toByte(), (lines shr 8).toByte()))
            out.write(rows, top * rb, lines * rb)
            top += lines
        }
        repeat(maxOf(0, feedLines)) { out.write(0x0A) }
        return out.toByteArray()
    }
}
