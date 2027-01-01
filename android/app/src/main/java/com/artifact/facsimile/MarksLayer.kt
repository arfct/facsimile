package com.artifact.facsimile

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.util.zip.Deflater
import java.util.zip.DeflaterOutputStream
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * The marks as the one picture that is sent, the layer (docs/plans/2026-12-30-draw-and-stickers.md,
 * "The payload, exactly"): [WIDTH] pixels for the sheet's width, from its top left corner to just
 * under the last mark. Every pixel is clear or one of four grays: a pixel is taken by its middle, so
 * a line has no gray edge, and the renderer dithers a sticker's grays. Pure Kotlin, as [Threshold] is.
 */
class MarksLayer private constructor(val height: Int, /** A byte a pixel, as [StickerArt.dots]. */ val pixels: ByteArray) {
    val width: Int get() = WIDTH

    fun pixel(x: Int, y: Int): Byte = pixels[y * WIDTH + x]

    /** A PNG with a palette of clear and the four grays, four bits a pixel. */
    fun png(): ByteArray {
        val packed = ByteArrayOutputStream()
        DeflaterOutputStream(packed, Deflater(Deflater.BEST_COMPRESSION), 1 shl 16).use { out ->
            val row = ByteArray(1 + WIDTH / 2) // filter: none
            for (y in 0 until height) {
                val from = y * WIDTH
                for (b in 0 until WIDTH / 2) {
                    val i = from + 2 * b
                    row[1 + b] = ((pixels[i].toInt() shl 4) or pixels[i + 1].toInt()).toByte()
                }
                out.write(row)
            }
        }
        val header = ByteArrayOutputStream()
        DataOutputStream(header).apply {
            writeInt(WIDTH)
            writeInt(height)
            writeByte(4) // bit depth
            writeByte(3) // colour type: palette
            writeByte(0) // compression
            writeByte(0) // filter
            writeByte(0) // interlace
        }
        val out = ByteArrayOutputStream()
        out.write(Threshold.PNG_SIGNATURE)
        Threshold.chunk(out, "IHDR", header.toByteArray())
        Threshold.chunk(out, "PLTE", ByteArray(3 * StickerArt.GRAYS.size) { StickerArt.GRAYS[it / 3].toByte() })
        // The first colour is clear; the others are solid.
        Threshold.chunk(out, "tRNS", byteArrayOf(0))
        Threshold.chunk(out, "IDAT", packed.toByteArray())
        Threshold.chunk(out, "IEND", ByteArray(0))
        return out.toByteArray()
    }

    companion object {
        /** Three pixels a dot at 384 dots, two at 576. */
        const val WIDTH = 1152
        /** A height of whole dots at 384 and at 576: the renderer would squeeze any other. */
        private const val WHOLE = 6
        const val MAX_HEIGHT = WIDTH * Marks.MAX_LENGTH.toInt()

        /** The layer of [marks]; null with none. */
        fun of(marks: Marks): MarksLayer? {
            if (marks.isEmpty) return null
            val height = (ceil((marks.bottom * WIDTH - 1e-3f) / WHOLE).toInt() * WHOLE).coerceIn(WHOLE, MAX_HEIGHT)
            val pixels = ByteArray(WIDTH * height)
            for (s in marks.strokes) {
                val ink = if (s.nib.isWhite) StickerArt.WHITE else StickerArt.BLACK
                cover(s, height) { x, y -> pixels[y * WIDTH + x] = ink }
            }
            for (s in marks.stickers) sticker(s, pixels, height)
            return MarksLayer(height, pixels)
        }

        /**
         * Every pixel under the nib, whose middle goes along the line where [Nib.snap] puts it, so
         * that a line is as thick wherever it is. A pixel can come more than once.
         */
        internal inline fun cover(stroke: Stroke, height: Int, ink: (Int, Int) -> Unit) {
            val line = stroke.line
            val nib = stroke.nib
            val tap = line.size == 2
            val rows = if (tap) nib.tap else nib.rows
            var lastX = Int.MIN_VALUE
            var lastY = Int.MIN_VALUE
            for (i in 0 until max(1, line.size / 2 - 1)) {
                val j = min(i + 1, line.size / 2 - 1)
                val ax = line[2 * i] * WIDTH
                val ay = line[2 * i + 1] * WIDTH
                val dx = line[2 * j] * WIDTH - ax
                val dy = line[2 * j + 1] * WIDTH - ay
                val steps = max(1, ceil(hypot(dx, dy)).toInt())
                for (k in 0..steps) {
                    val cx = nib.snap(ax + dx * k / steps, tap)
                    val cy = nib.snap(ay + dy * k / steps, tap)
                    if (cx == lastX && cy == lastY) continue
                    lastX = cx
                    lastY = cy
                    for (row in rows.indices) {
                        val y = cy - rows.size / 2 + row
                        if (y !in 0 until height) continue
                        for (x in max(0, cx - rows[row]) until min(WIDTH, cx + rows[row])) ink(x, y)
                    }
                }
            }
        }

        /** Scaled and turned with nearest neighbour, so its dots stay sharp; what is clear in it leaves what is under it. */
        private fun sticker(s: PlacedSticker, pixels: ByteArray, height: Int) {
            val art = StickerPixels(s)
            val x0 = max(0, floor((s.x - s.reachX) * WIDTH).toInt())
            val x1 = min(WIDTH - 1, ceil((s.x + s.reachX) * WIDTH).toInt())
            val y0 = max(0, floor(s.top * WIDTH).toInt())
            val y1 = min(height - 1, ceil(s.bottom * WIDTH).toInt())
            for (y in y0..y1) for (x in x0..x1) {
                val dot = art.at(x, y)
                if (dot != StickerArt.CLEAR) pixels[y * WIDTH + x] = dot
            }
        }
    }
}
