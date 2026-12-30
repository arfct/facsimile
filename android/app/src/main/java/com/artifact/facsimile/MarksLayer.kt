package com.artifact.facsimile

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.util.zip.Deflater
import java.util.zip.DeflaterOutputStream
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * The marks as the one picture that is sent, the layer (docs/plans/2026-12-30-draw-and-stickers.md,
 * "The payload, exactly"): [WIDTH] pixels for the sheet's width, from its top left corner to just
 * under the last mark. Every pixel is black, white or clear: a pixel is taken by its middle, so
 * there is no grey in it. Pure Kotlin, as [Threshold] is.
 */
class MarksLayer private constructor(val height: Int, /** A byte a pixel, as [StickerArt.dots]. */ val pixels: ByteArray) {
    val width: Int get() = WIDTH

    fun pixel(x: Int, y: Int): Byte = pixels[y * WIDTH + x]

    /** A PNG with a palette of clear, black and white, two bits a pixel. */
    fun png(): ByteArray {
        val packed = ByteArrayOutputStream()
        DeflaterOutputStream(packed, Deflater(Deflater.BEST_COMPRESSION), 1 shl 16).use { out ->
            val row = ByteArray(1 + WIDTH / 4) // filter: none
            for (y in 0 until height) {
                val from = y * WIDTH
                for (b in 0 until WIDTH / 4) {
                    val i = from + 4 * b
                    row[1 + b] = ((pixels[i].toInt() shl 6) or (pixels[i + 1].toInt() shl 4) or (pixels[i + 2].toInt() shl 2) or pixels[i + 3].toInt()).toByte()
                }
                out.write(row)
            }
        }
        val header = ByteArrayOutputStream()
        DataOutputStream(header).apply {
            writeInt(WIDTH)
            writeInt(height)
            writeByte(2) // bit depth
            writeByte(3) // colour type: palette
            writeByte(0) // compression
            writeByte(0) // filter
            writeByte(0) // interlace
        }
        val white = 0xFF.toByte()
        val out = ByteArrayOutputStream()
        out.write(Threshold.PNG_SIGNATURE)
        Threshold.chunk(out, "IHDR", header.toByteArray())
        Threshold.chunk(out, "PLTE", byteArrayOf(white, white, white, 0, 0, 0, white, white, white))
        // The first colour is clear; the others are solid.
        Threshold.chunk(out, "tRNS", byteArrayOf(0))
        Threshold.chunk(out, "IDAT", packed.toByteArray())
        Threshold.chunk(out, "IEND", ByteArray(0))
        return out.toByteArray()
    }

    companion object {
        /** Three pixels a dot at 384 dots, two at 576. */
        const val WIDTH = 1152
        const val MAX_HEIGHT = WIDTH * Marks.MAX_LENGTH.toInt()

        /** The layer of [marks]; null with none. */
        fun of(marks: Marks): MarksLayer? {
            if (marks.isEmpty) return null
            val height = ceil(marks.bottom * WIDTH - 1e-3f).toInt().coerceIn(1, MAX_HEIGHT)
            val pixels = ByteArray(WIDTH * height)
            for (s in marks.strokes) stroke(s, pixels, height)
            for (s in marks.stickers) sticker(s, pixels, height)
            return MarksLayer(height, pixels)
        }

        /** Every pixel with its middle within half the pen's width of the line. */
        private fun stroke(stroke: Stroke, pixels: ByteArray, height: Int) {
            val line = stroke.line
            val r = Pen.WIDTH * WIDTH / 2
            for (i in 0 until max(1, line.size / 2 - 1)) {
                val j = min(i + 1, line.size / 2 - 1)
                val ax = line[2 * i] * WIDTH
                val ay = line[2 * i + 1] * WIDTH
                val dx = line[2 * j] * WIDTH - ax
                val dy = line[2 * j + 1] * WIDTH - ay
                val l = dx * dx + dy * dy
                val x0 = max(0, floor(min(ax, ax + dx) - r).toInt())
                val x1 = min(WIDTH - 1, ceil(max(ax, ax + dx) + r).toInt())
                val y0 = max(0, floor(min(ay, ay + dy) - r).toInt())
                val y1 = min(height - 1, ceil(max(ay, ay + dy) + r).toInt())
                for (y in y0..y1) for (x in x0..x1) {
                    val px = x + 0.5f - ax
                    val py = y + 0.5f - ay
                    val t = if (l == 0f) 0f else ((px * dx + py * dy) / l).coerceIn(0f, 1f)
                    val ex = px - t * dx
                    val ey = py - t * dy
                    if (ex * ex + ey * ey <= r * r) pixels[y * WIDTH + x] = StickerArt.BLACK
                }
            }
        }

        /** Scaled and turned with nearest neighbour, so its dots stay sharp; what is clear in it leaves what is under it. */
        private fun sticker(s: PlacedSticker, pixels: ByteArray, height: Int) {
            val art = s.sticker.art
            val x0 = max(0, floor((s.x - s.reachX) * WIDTH).toInt())
            val x1 = min(WIDTH - 1, ceil((s.x + s.reachX) * WIDTH).toInt())
            val y0 = max(0, floor(s.top * WIDTH).toInt())
            val y1 = min(height - 1, ceil(s.bottom * WIDTH).toInt())
            for (y in y0..y1) for (x in x0..x1) {
                val (u, v) = s.local((x + 0.5f) / WIDTH, (y + 0.5f) / WIDTH)
                val col = floor((u / s.width + 0.5f) * art.width).toInt()
                val row = floor((v / s.height + 0.5f) * art.height).toInt()
                if (col !in 0 until art.width || row !in 0 until art.height) continue
                val dot = art.dots[row * art.width + col]
                if (dot != StickerArt.CLEAR) pixels[y * WIDTH + x] = dot
            }
        }
    }
}
