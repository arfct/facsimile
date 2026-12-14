package com.artifact.facsimile

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect

/**
 * A photo as the fax prints it: Atkinson-dithered to 1-bit, as the renderer
 * does (server/public/render/render.js, drawPhoto), so the FAX sheet can show
 * it in black and white before it is sent. As iOS (ios/ShareUI/Dither.swift).
 */
object Dither {
    /**
     * The width the renderer gives a photo on a 384-dot machine: the sheet
     * less its 8-dot padding on each side. The recipient's machine may be
     * wider; most are 384.
     */
    const val PREVIEW_DOTS = 368

    private val SPREAD = arrayOf(intArrayOf(1, 0), intArrayOf(2, 0), intArrayOf(-1, 1), intArrayOf(0, 1), intArrayOf(1, 1), intArrayOf(0, 2))

    /** [image] drawn [width] pixels wide on white, then dithered. */
    fun atkinson(image: Bitmap, width: Int = PREVIEW_DOTS): Bitmap {
        val height = maxOf(1, Math.round(image.height.toFloat() * width / image.width))
        val drawn = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        Canvas(drawn).apply {
            drawColor(Color.WHITE)
            drawBitmap(image, null, Rect(0, 0, width, height), Paint(Paint.FILTER_BITMAP_FLAG))
        }
        val argb = IntArray(width * height)
        drawn.getPixels(argb, 0, width, 0, 0, width, height)
        val out = atkinson(argb, width, height)
        for (i in argb.indices) argb[i] = if (out[i] == 0.toByte()) Color.BLACK else Color.WHITE
        drawn.setPixels(argb, 0, width, 0, 0, width, height)
        return drawn
    }

    /** ARGB pixels, row by row, to one byte each of 0 or 255 (-1): the luminance and error spread of render.js. */
    fun atkinson(argb: IntArray, width: Int, height: Int): ByteArray {
        val lum = FloatArray(width * height) { i ->
            val p = argb[i]
            0.2126f * ((p shr 16) and 0xFF) + 0.7152f * ((p shr 8) and 0xFF) + 0.0722f * (p and 0xFF)
        }
        for (y in 0 until height) {
            for (x in 0 until width) {
                val i = y * width + x
                val old = lum[i]
                val v = if (old < 128f) 0f else 255f
                val err = (old - v) / 8f
                lum[i] = v
                for (s in SPREAD) {
                    val nx = x + s[0]
                    val ny = y + s[1]
                    if (nx in 0 until width && ny < height) lum[ny * width + nx] += err
                }
            }
        }
        return ByteArray(lum.size) { if (lum[it] < 128f) 0 else 255.toByte() }
    }
}
