package com.artifact.facsimile

import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/** Part of a sheet in its printed dots: a byte a dot, clear, black or white as in [StickerArt], from [left], [top]. */
class DotPicture(val left: Int, val top: Int, val width: Int, val height: Int, val dots: ByteArray)

/**
 * The marks as they print on a sheet [dots][strokes] wide, for the sheet being written. Each dot is
 * taken from the [MarksLayer] pixels under it by the renderer's own rule (`drawLayer` in
 * `server/public/render/render.js`): at least half covered, black or white, a sticker's grays
 * dithered with Bayer's 2x2 matrix on the sheet's dots. Pure Kotlin.
 */
object MarksDots {
    private val BAYER = intArrayOf(0, 2, 3, 1)

    /** The [strokes] in one picture; null when none is on the sheet. */
    fun strokes(strokes: List<Stroke>, dots: Int): DotPicture? {
        if (strokes.isEmpty()) return null
        val k = MarksLayer.WIDTH / dots
        val left = max(0, floor(strokes.minOf { it.left } * dots).toInt())
        val right = min(dots, ceil(strokes.maxOf { it.right } * dots).toInt())
        val top = max(0, floor(strokes.minOf { it.top } * dots).toInt())
        val bottom = min(dots * Marks.MAX_LENGTH.toInt(), ceil(strokes.maxOf { it.bottom } * dots).toInt())
        val w = right - left
        val h = bottom - top
        if (w <= 0 || h <= 0) return null
        // A bit for each layer pixel of a dot, and those of them that are white.
        val covered = ShortArray(w * h)
        val white = ShortArray(w * h)
        for (s in strokes) {
            MarksLayer.cover(s, bottom * k) { x, y ->
                val col = x / k - left
                val row = y / k - top
                if (col in 0 until w && row in 0 until h) {
                    val i = row * w + col
                    val bit = 1 shl (y % k * k + x % k)
                    covered[i] = (covered[i].toInt() or bit).toShort()
                    white[i] = (if (s.nib.isWhite) white[i].toInt() or bit else white[i].toInt() and bit.inv()).toShort()
                }
            }
        }
        return DotPicture(left, top, w, h, ByteArray(w * h) {
            val count = Integer.bitCount(covered[it].toInt())
            when {
                2 * count < k * k -> StickerArt.CLEAR
                255 * Integer.bitCount(white[it].toInt()) < 128 * count -> StickerArt.BLACK
                else -> StickerArt.WHITE
            }
        })
    }

    /** One sticker, its parts off the sheet's sides too. */
    fun sticker(s: PlacedSticker, dots: Int): DotPicture {
        val k = MarksLayer.WIDTH / dots
        val left = floor((s.x - s.reachX) * dots).toInt()
        val top = floor(s.top * dots).toInt()
        val w = max(1, ceil((s.x + s.reachX) * dots).toInt() - left)
        val h = max(1, ceil(s.bottom * dots).toInt() - top)
        val pixels = StickerPixels(s)
        val out = ByteArray(w * h)
        for (row in 0 until h) for (col in 0 until w) {
            val x = left + col
            val y = top + row
            var covered = 0
            var sum = 0
            for (v in 0 until k) for (u in 0 until k) {
                val p = pixels.at(x * k + u, y * k + v)
                if (p != StickerArt.CLEAR) {
                    covered++
                    sum += StickerArt.GRAYS[p.toInt()]
                }
            }
            if (2 * covered < k * k) continue
            val middle = pixels.at(x * k + k / 2, y * k + k / 2)
            val black = if (middle == StickerArt.DARK || middle == StickerArt.LIGHT) {
                val level = BAYER[Math.floorMod(y, 2) * 2 + Math.floorMod(x, 2)]
                StickerArt.GRAYS[middle.toInt()] * 8 < (2 * level + 1) * 255
            } else {
                sum < 128 * covered
            }
            out[row * w + col] = if (black) StickerArt.BLACK else StickerArt.WHITE
        }
        return DotPicture(left, top, w, h, out)
    }
}

/** A placed sticker by [MarksLayer] pixel, with nearest neighbour. */
internal class StickerPixels(private val s: PlacedSticker) {
    private val art = s.sticker.art
    private val cos = cos(s.turn * PI / 180).toFloat()
    private val sin = sin(s.turn * PI / 180).toFloat()
    private val height = s.height

    fun at(x: Int, y: Int): Byte {
        val dx = (x + 0.5f) / MarksLayer.WIDTH - s.x
        val dy = (y + 0.5f) / MarksLayer.WIDTH - s.y
        val col = floor(((dx * cos + dy * sin) / s.width + 0.5f) * art.width).toInt()
        val row = floor(((dy * cos - dx * sin) / height + 0.5f) * art.height).toInt()
        if (col !in 0 until art.width || row !in 0 until art.height) return StickerArt.CLEAR
        return art.dots[row * art.width + col]
    }
}
