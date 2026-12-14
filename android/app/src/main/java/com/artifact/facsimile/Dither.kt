package com.artifact.facsimile

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import kotlin.math.exp
import kotlin.math.floor

/**
 * A photo as the fax prints it: dithered to 1-bit by one of five methods,
 * with optional auto levels, so the FAX sheet can show it in black and white
 * before it is sent, with high contrast and standard mode. A port of server/public/render/dither.js, line for line:
 * given the same luminance it gives the same dots (tools/dither-fixtures,
 * DitherTest). Every step is plain Double arithmetic in dither.js's order;
 * levels use an integer histogram; the eye filter in DBS is rounded to six
 * decimals. As iOS (ios/ShareUI/Dither.swift).
 *
 * docs/plans/2026-12-13-photo-dithering.md has the methods and the reasons.
 */
object Dither {
    /**
     * The width the renderer gives a photo on a 384-dot machine: the sheet
     * less its 8-dot padding on each side. The recipient's machine may be
     * wider; most are 384.
     */
    const val PREVIEW_DOTS = 368

    /** The order the FAX sheet's preview swipes through; the first is the default. */
    enum class Method(val wire: String, val label: String) {
        DBS("dbs", "DBS"),
        FLOYD_STEINBERG("floyd-steinberg", "FLOYD–STEINBERG"),
        ATKINSON("atkinson", "ATKINSON"),
        BAYER("bayer", "BAYER"),
        HALFTONE("halftone", "HALFTONE"),
        ;

        companion object {
            val DEFAULT = DBS
            fun fromWire(name: String?): Method? = entries.firstOrNull { it.wire == name }
        }
    }

    /** How one photo is dithered: what the payload names and the preview shows. Options are off for a new photo. */
    data class Choice(
        val method: Method = Method.DEFAULT,
        val levels: Boolean = false,
        val contrast: Boolean = false,
        val standard: Boolean = false,
    )

    /** A photo drawn at the dots it prints at, as luminance 0..255, row by row. */
    class Gray(val width: Int, val height: Int, val lum: DoubleArray)

    // Levels

    /**
     * Stretches luminance so the darkest 1% is black and the lightest 1% white.
     * In place; returns whether it changed anything.
     */
    fun levels(lum: DoubleArray): Boolean {
        val n = lum.size
        if (n == 0) return false
        val hist = IntArray(256)
        for (i in 0 until n) hist[minOf(255.0, maxOf(0.0, floor(lum[i]))).toInt()]++
        var lo = 0
        var hi = 255
        var cum = 0L
        for (b in 0 until 256) {
            cum += hist[b]
            if (cum * 100 > n) {
                lo = b
                break
            }
        }
        cum = 0L
        for (b in 0 until 256) {
            cum += hist[b]
            if (cum * 100 >= n.toLong() * 99) {
                hi = b + 1
                break
            }
        }
        if (hi - lo < 2) return false
        val k = 255.0 / (hi - lo)
        for (i in 0 until n) lum[i] = minOf(255.0, maxOf(0.0, (lum[i] - lo) * k))
        return true
    }

    // Error diffusion

    /** kernel: dx, dy, weight triples; weights over div. */
    private fun diffuse(lum: DoubleArray, w: Int, h: Int, kernel: IntArray, div: Int): ByteArray {
        val l = lum.copyOf()
        val out = ByteArray(w * h)
        for (y in 0 until h) {
            for (x in 0 until w) {
                val i = y * w + x
                val old = l[i]
                val v = if (old < 128.0) 0.0 else 255.0
                if (v == 0.0) out[i] = 1
                val err = (old - v) / div
                var s = 0
                while (s < kernel.size) {
                    val nx = x + kernel[s]
                    val ny = y + kernel[s + 1]
                    if (nx >= 0 && nx < w && ny < h) l[ny * w + nx] += err * kernel[s + 2]
                    s += 3
                }
            }
        }
        return out
    }

    private val ATKINSON = intArrayOf(1, 0, 1, 2, 0, 1, -1, 1, 1, 0, 1, 1, 1, 1, 1, 0, 2, 1)
    private val FLOYD = intArrayOf(1, 0, 7, -1, 1, 3, 0, 1, 5, 1, 1, 1)

    // Ordered

    /** A threshold matrix of ranks 0..n²-1: black when luminance is below (rank + 0.5) / n² × 255. */
    private fun threshold(lum: DoubleArray, w: Int, h: Int, ranks: IntArray, n: Int): ByteArray {
        val out = ByteArray(w * h)
        val cells = n * n
        for (y in 0 until h) {
            for (x in 0 until w) {
                val t = ((ranks[(y % n) * n + (x % n)] + 0.5) / cells) * 255
                if (lum[y * w + x] < t) out[y * w + x] = 1
            }
        }
        return out
    }

    /** Bayer's 8×8 ordered matrix. */
    val BAYER: IntArray = run {
        var m = intArrayOf(0)
        var n = 1
        while (n < 8) {
            val next = IntArray(4 * n * n)
            for (y in 0 until n) {
                for (x in 0 until n) {
                    val v = 4 * m[y * n + x]
                    next[y * 2 * n + x] = v
                    next[y * 2 * n + x + n] = v + 2
                    next[(y + n) * 2 * n + x] = v + 3
                    next[(y + n) * 2 * n + x + n] = v + 1
                }
            }
            m = next
            n *= 2
        }
        m
    }

    /**
     * A clustered-dot screen at 45°: two dots per 8×8 tile in the rotated
     * coordinates u = x - y, v = x + y, growing from their centres. On a
     * 203 dpi head, about 36 lines per inch.
     */
    val HALFTONE: IntArray = run {
        val keys = mutableListOf<IntArray>()
        for (y in 0 until 8) {
            for (x in 0 until 8) {
                val du = (((x - y) % 8) + 8) % 8 - 4
                val dv = ((x + y) % 8) - 4
                keys += intArrayOf(du * du + dv * dv, y * 8 + x)
            }
        }
        // Stable, as Array.prototype.sort, and ties fall to the index anyway.
        val sorted = keys.sortedWith(compareBy<IntArray>({ it[0] }, { it[1] }))
        val ranks = IntArray(64)
        // Centres first: the nearest pixel turns black at the lightest grey.
        sorted.forEachIndexed { pos, key -> ranks[key[1]] = 63 - pos }
        ranks
    }

    // Direct binary search (Analoui and Allebach 1992)

    private const val SIGMA = 1.2
    private const val R = 6
    private const val PASSES = 8
    private const val SIDE = 2 * R + 1

    /** JavaScript's Math.round. */
    private fun jsRound(x: Double): Double = floor(x + 0.5)

    /** The eye's autocorrelation, rounded to six decimals so no platform's exp() can disagree. */
    val CPP: DoubleArray = run {
        val c = DoubleArray(SIDE * SIDE)
        for (dy in -R..R) {
            for (dx in -R..R) {
                val e = exp(-(dy * dy + dx * dx).toDouble() / (4 * SIGMA * SIGMA))
                c[(dy + R) * SIDE + dx + R] = jsRound(e * 1e6) / 1e6
            }
        }
        c
    }

    /**
     * Starting from Floyd–Steinberg, toggles a dot or swaps it with a
     * neighbour wherever that brings the dots, as the eye blurs them, closer
     * to the photo; repeats until a pass changes nothing, at most PASSES times.
     */
    private fun dbs(lum: DoubleArray, w: Int, h: Int): ByteArray {
        val out = diffuse(lum, w, h, FLOYD, 16)
        val n = w * h
        val e = DoubleArray(n)
        for (i in 0 until n) e[i] = out[i] - (1 - lum[i] / 255)
        // err = e convolved with CPP.
        val err = DoubleArray(n)
        for (y in 0 until h) {
            for (x in 0 until w) {
                val v = e[y * w + x]
                if (v == 0.0) continue
                for (ky in -R..R) {
                    val qy = y + ky
                    if (qy < 0 || qy >= h) continue
                    for (kx in -R..R) {
                        val qx = x + kx
                        if (qx < 0 || qx >= w) continue
                        err[qy * w + qx] += v * CPP[(ky + R) * SIDE + kx + R]
                    }
                }
            }
        }
        val c0 = CPP[R * SIDE + R]
        fun add(py: Int, px: Int, a: Int) {
            out[py * w + px] = (out[py * w + px].toInt() xor 1).toByte()
            for (ky in -R..R) {
                val qy = py + ky
                if (qy < 0 || qy >= h) continue
                for (kx in -R..R) {
                    val qx = px + kx
                    if (qx < 0 || qx >= w) continue
                    err[qy * w + qx] += a * CPP[(ky + R) * SIDE + kx + R]
                }
            }
        }
        for (pass in 0 until PASSES) {
            var changed = 0
            for (y in 0 until h) {
                for (x in 0 until w) {
                    val i = y * w + x
                    // a0: the change in darkness if this dot flips.
                    val a0 = if (out[i].toInt() != 0) -1 else 1
                    var best = c0 + 2 * a0 * err[i]
                    var by = 0
                    var bx = 0
                    var swap = false
                    if (best >= 0.0) best = 0.0
                    for (dy in -1..1) {
                        for (dx in -1..1) {
                            if (dy == 0 && dx == 0) continue
                            val ny = y + dy
                            val nx = x + dx
                            if (ny < 0 || ny >= h || nx < 0 || nx >= w) continue
                            val j = ny * w + nx
                            if (out[j] == out[i]) continue
                            val d = 2 * c0 - 2 * CPP[(dy + R) * SIDE + dx + R] + 2 * a0 * (err[i] - err[j])
                            if (d < best) {
                                best = d
                                by = dy
                                bx = dx
                                swap = true
                            }
                        }
                    }
                    if (best < 0.0) {
                        changed++
                        add(y, x, a0)
                        if (swap) add(y + by, x + bx, -a0)
                    }
                }
            }
            if (changed == 0) break
        }
        return out
    }

    // Options

    /**
     * High contrast: the cheap scanner of a 1990s fax. An S-curve sends
     * everything below 64 to black and above 192 to white; only the midtones
     * between are left to dither. In place.
     */
    fun crush(lum: DoubleArray) {
        for (i in lum.indices) {
            val t = minOf(1.0, maxOf(0.0, (lum[i] - 64) / 128))
            lum[i] = 255 * t * t * (3 - 2 * t)
        }
    }

    /**
     * Standard mode: Group 3's 98 lines per inch, half the 196 of fine mode
     * and of a 203 dpi head. Each pair of rows is averaged, dithered as one,
     * and printed twice. An odd last row stands alone.
     */
    private fun halveRows(lum: DoubleArray, w: Int, h: Int): DoubleArray {
        val hh = (h + 1) / 2
        val out = DoubleArray(w * hh)
        for (y in 0 until hh) {
            val a = 2 * y * w
            val b = if (2 * y + 1 < h) a + w else a
            for (x in 0 until w) out[y * w + x] = (lum[a + x] + lum[b + x]) / 2
        }
        return out
    }

    private fun method1(lum: DoubleArray, w: Int, h: Int, method: Method): ByteArray = when (method) {
        Method.DBS -> dbs(lum, w, h)
        Method.FLOYD_STEINBERG -> diffuse(lum, w, h, FLOYD, 16)
        Method.BAYER -> threshold(lum, w, h, BAYER, 8)
        Method.HALFTONE -> threshold(lum, w, h, HALFTONE, 8)
        Method.ATKINSON -> diffuse(lum, w, h, ATKINSON, 8)
    }

    // Entry points

    /**
     * [lum]: luminance 0..255 per pixel, row by row. Returns one byte per
     * pixel, 1 for a black dot. Options apply in this order: levels,
     * contrast, standard. [lum] is not changed; they work on a copy.
     */
    fun dither(lum: DoubleArray, width: Int, height: Int, method: Method, levels: Boolean, contrast: Boolean, standard: Boolean): ByteArray {
        val l = lum.copyOf()
        if (levels) levels(l)
        if (contrast) crush(l)
        if (!standard) return method1(l, width, height, method)
        val half = method1(halveRows(l, width, height), width, (height + 1) / 2, method)
        val out = ByteArray(width * height)
        for (y in 0 until height) System.arraycopy(half, (y shr 1) * width, out, y * width, width)
        return out
    }

    fun dither(lum: DoubleArray, width: Int, height: Int, choice: Choice): ByteArray =
        dither(lum, width, height, choice.method, choice.levels, choice.contrast, choice.standard)

    /** The renderer's luminance of an ARGB pixel. */
    fun luminance(argb: Int): Double =
        0.2126 * ((argb shr 16) and 0xFF) + 0.7152 * ((argb shr 8) and 0xFF) + 0.0722 * (argb and 0xFF)

    /** [image] drawn [width] pixels wide on white, as luminance. */
    fun gray(image: Bitmap, width: Int = PREVIEW_DOTS): Gray {
        val height = maxOf(1, Math.round(image.height.toDouble() * width / image.width).toInt())
        val drawn = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val src = if (image.config == Bitmap.Config.HARDWARE) image.copy(Bitmap.Config.ARGB_8888, false) else image
        Canvas(drawn).apply {
            drawColor(Color.WHITE)
            drawBitmap(src, null, Rect(0, 0, width, height), Paint(Paint.FILTER_BITMAP_FLAG))
        }
        val argb = IntArray(width * height)
        drawn.getPixels(argb, 0, width, 0, 0, width, height)
        drawn.recycle()
        return Gray(width, height, DoubleArray(argb.size) { luminance(argb[it]) })
    }

    /** [gray] dithered, as a black and white bitmap. */
    fun bitmap(gray: Gray, choice: Choice): Bitmap {
        val dots = dither(gray.lum, gray.width, gray.height, choice)
        val argb = IntArray(dots.size) { if (dots[it].toInt() != 0) Color.BLACK else Color.WHITE }
        return Bitmap.createBitmap(argb, gray.width, gray.height, Bitmap.Config.ARGB_8888)
    }

    /** [image] drawn [width] pixels wide on white, then dithered. */
    fun bitmap(image: Bitmap, choice: Choice = Choice(), width: Int = PREVIEW_DOTS): Bitmap = bitmap(gray(image, width), choice)
}
