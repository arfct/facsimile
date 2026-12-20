/*
 * Ported from CTP500-Print-Server's ctp500/catproto.py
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
 * The "cat printer" dialect most CTP500 units speak. Every command is a framed packet:
 *
 *     51 78 <cmd> 00 <len lo> <len hi> <payload> <crc8 of payload> FF
 *
 *     A4 [30+n]      darkness level n = 1..5
 *     AF [lo hi]     heating energy
 *     BE [0|1]       image or text mode
 *     BD [n]         motor speed (also sent every 200 rows)
 *     A2 [48 bytes]  one row, LSB = leftmost dot, 1 = black
 *     BF [runs]      one row run-length coded: (colour << 7) | count, used when shorter than A2
 *     A3 [00]        device state; answered with 51 78 A3 01 ...
 *     AE [10] / [00] printer -> host: pause / resume sending
 *
 * Job layout as catproto.build_job: energy 14000, speed 20 ("normal"). The P1
 * takes the same packets laid out differently: see [PrinterProfile.P1].
 */
object CatProtocol {
    const val DEVICE_STATE = 0xA3
    const val FLOW = 0xAE
    const val SPEED = 20
    const val ROW_FEED_EVERY = 200

    /** The "normal" darkness preset: level 3, energy 14000. */
    const val LEVEL = 3
    const val ENERGY = 14000

    /** Blank rows fed after a job to clear the tear bar (the reference's default). */
    const val FEED_DOTS = 96

    private val PREFIX = byteArrayOf(0x51, 0x78)

    /** CRC-8, polynomial 0x07, initial value 0. */
    fun crc8(data: ByteArray, from: Int = 0, to: Int = data.size): Int {
        var crc = 0
        for (i in from until to) {
            crc = crc xor (data[i].toInt() and 0xFF)
            repeat(8) {
                crc = if (crc and 0x80 != 0) ((crc shl 1) xor 0x07) and 0xFF else (crc shl 1) and 0xFF
            }
        }
        return crc
    }

    fun packet(cmd: Int, payload: ByteArray): ByteArray {
        val n = payload.size
        val out = ByteArray(n + 8)
        out[0] = 0x51
        out[1] = 0x78
        out[2] = cmd.toByte()
        out[3] = 0
        out[4] = (n and 0xFF).toByte()
        out[5] = (n shr 8).toByte()
        payload.copyInto(out, 6)
        out[6 + n] = crc8(payload).toByte()
        out[7 + n] = 0xFF.toByte()
        return out
    }

    class Packet(val cmd: Int, val payload: ByteArray, val end: Int)

    /** Every well-formed packet in a byte stream, in order; garbage is skipped. */
    fun parsePackets(data: ByteArray): List<Packet> {
        val out = ArrayList<Packet>()
        var i = 0
        while (true) {
            i = indexOfPrefix(data, i)
            if (i < 0 || i + 6 > data.size) return out
            val n = (data[i + 4].toInt() and 0xFF) or ((data[i + 5].toInt() and 0xFF) shl 8)
            val end = i + 6 + n + 2
            if (end > data.size) return out
            if ((data[end - 1].toInt() and 0xFF) == 0xFF && (data[end - 2].toInt() and 0xFF) == crc8(data, i + 6, i + 6 + n)) {
                out.add(Packet(data[i + 2].toInt() and 0xFF, data.copyOfRange(i + 6, i + 6 + n), end))
                i = end
            } else {
                i += 1
            }
        }
    }

    private fun indexOfPrefix(data: ByteArray, from: Int): Int {
        for (i in from until data.size - 1) if (data[i] == PREFIX[0] && data[i + 1] == PREFIX[1]) return i
        return -1
    }

    /** True when [data] holds a state reply: the printer speaks this dialect. */
    fun isStateReply(data: ByteArray): Boolean = parsePackets(data).any { it.cmd == DEVICE_STATE }

    /** True = the printer asked to pause, false = resume, null = no flow packet in [data]. */
    fun flowSignal(data: ByteArray): Boolean? {
        var signal: Boolean? = null
        for (p in parsePackets(data)) if (p.cmd == FLOW && p.payload.isNotEmpty()) signal = p.payload[0].toInt() != 0
        return signal
    }

    /** The first byte of an A3 reply: 0x01 out of paper or lid open, 0x04 too hot, 0x08 battery low. */
    fun stateFlags(data: ByteArray): Int? =
        parsePackets(data).firstOrNull { it.cmd == DEVICE_STATE && it.payload.isNotEmpty() }?.let { it.payload[0].toInt() and 0xFF }

    fun stateRequest(): ByteArray = packet(DEVICE_STATE, byteArrayOf(0))

    /** One packed row (MSB first, 1 = black) run-length coded, or null when the raw row is shorter. */
    internal fun rle(row: ByteArray, from: Int, rowBytes: Int): ByteArray? {
        val runs = ByteArrayOutputStream()
        var color = -1
        var count = 0
        val limit = rowBytes
        for (i in from until from + rowBytes) {
            val byte = row[i].toInt() and 0xFF
            for (bit in 7 downTo 0) {
                val px = (byte shr bit) and 1
                if (px == color) {
                    count++
                    continue
                }
                if (color >= 0) {
                    while (count > 127) {
                        runs.write((color shl 7) or 127)
                        count -= 127
                    }
                    runs.write((color shl 7) or count)
                    if (runs.size() > limit) return null
                }
                color = px
                count = 1
            }
        }
        while (count > 127) {
            runs.write((color shl 7) or 127)
            count -= 127
        }
        runs.write((color shl 7) or count)
        return if (runs.size() <= limit) runs.toByteArray() else null
    }

    private val LSB = ByteArray(256) { i -> (Integer.reverse(i) ushr 24).toByte() }

    /** A complete job from packed rows (MSB = leftmost, 1 = black), laid out for [profile]. */
    fun buildJob(rows: ByteArray, height: Int, profile: PrinterProfile = PrinterProfile.CTP500): ByteArray = when (profile) {
        PrinterProfile.P1 -> buildP1Job(rows, height)
        // ESC/POS-only profiles never take a cat job; the CTP500's if asked.
        else -> buildCtp500Job(rows, height)
    }

    /** The CTP500 job: rows, then [feedDots] blank rows. */
    fun buildCtp500Job(rows: ByteArray, height: Int, feedDots: Int = FEED_DOTS): ByteArray {
        val rb = PrinterRaster.ROW_BYTES
        require(rows.size == rb * height) { "expected ${rb * height} bytes for $height rows, got ${rows.size}" }
        val feed = maxOf(0, feedDots)
        val all = rows.copyOf(rows.size + rb * feed)
        val total = height + feed
        val out = ByteArrayOutputStream(all.size + 1024)
        out.write(packet(0xA4, byteArrayOf((0x30 + LEVEL).toByte())))
        out.write(packet(0xAF, byteArrayOf((ENERGY and 0xFF).toByte(), (ENERGY shr 8).toByte())))
        out.write(packet(0xBE, byteArrayOf(0)))
        out.write(packet(0xBD, byteArrayOf(SPEED.toByte())))
        for (y in 0 until total) {
            val coded = rle(all, y * rb, rb)
            if (coded != null) {
                out.write(packet(0xBF, coded))
            } else {
                out.write(packet(0xA2, ByteArray(rb) { x -> LSB[all[y * rb + x].toInt() and 0xFF] }))
            }
            if ((y + 1) % ROW_FEED_EVERY == 0) out.write(packet(0xBD, byteArrayOf(SPEED.toByte())))
        }
        out.write(packet(0xBD, byteArrayOf(0)))
        out.write(packet(DEVICE_STATE, byteArrayOf(0)))
        return out.toByteArray()
    }

    /** The P1's energy, speed and feed, from Dan's protocol notes. */
    const val P1_ENERGY = 5000
    const val P1_SPEED = 10
    const val P1_FEED_DOTS = 96

    /**
     * The P1 job (tools/printer-fixtures.py p1_job): A8, energy, image mode, speed once,
     * the rows (BF only when the run-length row is under 48 bytes, else A2), A1 to feed,
     * then A8 and A3 so the printer answers when it gets there. No A4, no BD repeats.
     */
    fun buildP1Job(rows: ByteArray, height: Int): ByteArray {
        val rb = PrinterRaster.ROW_BYTES
        require(rows.size == rb * height) { "expected ${rb * height} bytes for $height rows, got ${rows.size}" }
        val out = ByteArrayOutputStream(rows.size + height * 8 + 64)
        out.write(packet(0xA8, byteArrayOf(0)))
        out.write(packet(0xAF, byteArrayOf((P1_ENERGY and 0xFF).toByte(), (P1_ENERGY shr 8).toByte())))
        out.write(packet(0xBE, byteArrayOf(0)))
        out.write(packet(0xBD, byteArrayOf(P1_SPEED.toByte())))
        for (y in 0 until height) {
            val coded = rle(rows, y * rb, rb)
            if (coded != null && coded.size < rb) {
                out.write(packet(0xBF, coded))
            } else {
                out.write(packet(0xA2, ByteArray(rb) { x -> LSB[rows[y * rb + x].toInt() and 0xFF] }))
            }
        }
        out.write(packet(0xA1, byteArrayOf((P1_FEED_DOTS and 0xFF).toByte(), (P1_FEED_DOTS shr 8).toByte())))
        out.write(packet(0xA8, byteArrayOf(0)))
        out.write(packet(DEVICE_STATE, byteArrayOf(0)))
        return out.toByteArray()
    }
}

/**
 * Which cat-dialect printer this is, by its advertised name: `P1-…` is the P1
 * (Dan's P1-85F9), anything else the CTP500. The profile sets the job layout
 * and the write pacing.
 */
enum class PrinterProfile(val label: String, val dots: Int, val escPosOnly: Boolean = false) {
    CTP500("CTP500", 384),
    P1("P1", 384),
    /** Phomemo's M02 family: ESC/POS raster with Phomemo's header and footer. */
    M02("M02", 384, true),
    M02S("M02S", 512, true),
    M02_PRO("M02 PRO", 576, true),
    /** The NETUM NT-861: generic ESC/POS, 576 dots, a cutter. */
    NT861("NT-861", 576, true),
    /** The Epson TM-m30III: ESC/POS, 576 dots, a cutter, no buzzer. docs/plans/2026-12-18-epson-tm-m30iii.md. */
    TM_M30III("TM-M30III", 576, true),
    /** Any other ESC/POS receipt printer found on the network: 80 mm, 576 dots, GS v 0, a cutter. */
    ESCPOS80("ESC/POS 80MM", 576, true);

    val rowBytes: Int get() = (dots + 7) / 8

    /** Takes GS ( L stored raster (the Epson TM-m30III command set): the NT-861 and the TM-m30III. MORE SETTINGS offers STORE THEN PRINT. */
    val storesBands: Boolean get() = this == NT861 || this == TM_M30III

    /**
     * STORE THEN PRINT starts on: the NT-861 (GS ( L bands) and the TM-m30III (whole GS 8 L
     * blocks, [RasterJobs.EPSON_STORED_ROWS], measured 2026-12-20). docs/plans/2026-12-18-epson-tm-m30iii.md.
     */
    val storesBandsByDefault: Boolean get() = this == NT861 || this == TM_M30III

    /**
     * Maker and model, as the app shows a printer saved with this profile from a network probe
     * (its `GS I` answer), not from a Bluetooth name. Null for the cat-dialect models, which
     * advertise no maker. Same as iOS's `CatProtocol.Profile.makerModel`.
     */
    val makerModel: String? get() = when (this) {
        CTP500, P1 -> null
        M02 -> "PHOMEMO M02"
        M02S -> "PHOMEMO M02S"
        M02_PRO -> "PHOMEMO M02 PRO"
        NT861 -> "NETUM NT-861"
        TM_M30III -> "EPSON TM-M30III"
        ESCPOS80 -> "ESC/POS PRINTER"
    }

    /** Signals a full buffer with XOFF and XON, as a serial receipt printer. Not the Phomemos: their replies are binary. */
    val xonXoff: Boolean get() = this == NT861

    /**
     * Prints the fax upside down by default, so its bottom comes out first: the Phomemo M02 family,
     * whose paper leaves the head facing away from the reader, the NT-861 and the TM-m30III (the
     * NT-861's body). docs/plans/2026-12-13-fast-multi-printer.md.
     */
    val rotatesByDefault: Boolean get() = this == M02 || this == M02S || this == M02_PRO || this == NT861 || this == TM_M30III

    /** A receipt printer with a cutter: MORE SETTINGS offers CUT. */
    val isReceipt: Boolean get() = this == NT861 || this == TM_M30III || this == ESCPOS80

    /** A receipt printer that takes `ESC B`: MORE SETTINGS offers BEEP. Not the TM-m30III: no buzzer, and `ESC B` is not Epson's. */
    val beeps: Boolean get() = isReceipt && this != TM_M30III

    companion object {
        /**
         * By advertised name: `P1-` is the P1; `M02S`, `M02 Pro`, other `M02` and `T02` the Phomemos;
         * `TM-m30III_xxxxxx` (or `TM-m30III-H_xxxxxx`) the Epson TM-m30III; `NT-861`, `NT-H861`,
         * `NETUM` or `TM-m30` (exactly `TM-m30III` is the NT-861's default name) the NT-861; anything
         * else, the Epson's Low Energy name (`…-L`) included, the CTP500.
         * docs/plans/2026-12-13-phomemo-netum.md, docs/plans/2026-12-18-epson-tm-m30iii.md.
         */
        fun forName(name: String?): PrinterProfile {
            val n = name?.uppercase() ?: return CTP500
            epsonBluetooth(n)?.let { return if (it) TM_M30III else CTP500 }
            return when {
                n.startsWith("P1-") -> P1
                "M02S" in n -> M02S
                "M02 PRO" in n || "M02PRO" in n || "M02_PRO" in n -> M02_PRO
                "M02" in n || "T02" in n -> M02
                listOf("NT-861", "NT-H861", "NT861", "NETUM", "TM-M30").any { it in n } -> NT861
                else -> CTP500
            }
        }

        /**
         * A printer's name in the app, from the name it advertises: maker and model, matched as
         * [forName] matches. Null for a name that says neither (a CTP500 or P1 advertises no maker),
         * which shows as it is. Same as iOS's `CatProtocol.Profile.modelName(advertised:)`.
         */
        fun modelName(advertised: String?): String? {
            val n = advertised?.uppercase() ?: return null
            epsonBluetooth(n)?.let { return if (it) "EPSON TM-M30III" else null }
            return when {
                "M02S" in n -> "PHOMEMO M02S"
                "M02 PRO" in n || "M02PRO" in n || "M02_PRO" in n -> "PHOMEMO M02 PRO"
                "M02X" in n -> "PHOMEMO M02X"
                "M02" in n -> "PHOMEMO M02"
                "T02" in n -> "PHOMEMO T02"
                listOf("NT-861", "NT-H861", "NT861", "NETUM", "TM-M30").any { it in n } -> "NETUM NT-861"
                else -> null
            }
        }

        /**
         * An Epson TM-m30III's Bluetooth name, upper-cased: `TM-M30III_` or `TM-M30III-H_` and its
         * serial. True for its Classic name, false for its Low Energy name (ending `-L`, which needs
         * Epson's SDK), null for any other name (exactly `TM-M30III` is the NT-861).
         */
        fun epsonBluetooth(n: String): Boolean? {
            val prefix = listOf("TM-M30III_", "TM-M30III-H_").firstOrNull { n.startsWith(it) } ?: return null
            if (n.length <= prefix.length) return null
            return !n.endsWith("-L")
        }
    }
}
