package com.artifact.facsimile

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.sqrt

/**
 * A photo as the fax prints it: dithered to 1-bit by one of seven methods,
 * with optional auto levels, so the FAX sheet can show it in black and white
 * before it is sent, and with high contrast. A port of server/public/render/dither.js, line for line:
 * given the same luminance it gives the same dots (tools/dither-fixtures,
 * DitherTest). Every step is plain Double arithmetic in dither.js's order;
 * levels use an integer histogram; the eye filter in DBS is rounded to six
 * decimals. As iOS (ios/ShareUI/Dither.swift).
 *
 * docs/plans/2026-12-13-photo-dithering.md has the methods and the reasons.
 */
object Dither {
    /**
     * The width the renderer gives a photo on a 384-dot machine: the whole
     * sheet, edge to edge. The FAX sheet draws its photos at the default
     * printer's width instead ([PreviewDots]); this is the width when none is given.
     */
    const val PREVIEW_DOTS = 384

    /** The rows of an image [width] by [height] drawn [dots] wide, at least one. */
    fun rows(width: Int, height: Int, dots: Int): Int = maxOf(1, Math.round(height.toDouble() * dots / maxOf(1, width)).toInt())

    /** The order the FAX sheet's preview swipes through; the first is the default. */
    enum class Method(val wire: String, val label: String) {
        ATKINSON("atkinson", "ATKINSON"),
        DBS("dbs", "DBS"),
        FLOYD_STEINBERG("floyd-steinberg", "FLOYD–STEINBERG"),
        BAYER("bayer", "BAYER"),
        HALFTONE("halftone", "HALFTONE"),
        THRESHOLD("threshold", "THRESHOLD"),
        VON_B("von-b", "VON B"),
        ;

        companion object {
            val DEFAULT = ATKINSON
            fun fromWire(name: String?): Method? = entries.firstOrNull { it.wire == name }
        }
    }

    /** How one photo is dithered: what the payload names and the preview shows. Options are off for a new photo. */
    data class Choice(
        val method: Method = Method.DEFAULT,
        val levels: Boolean = false,
        val contrast: Boolean = false,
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
    /** Threshold, for line art and text: black below mid-grey, no dithering. */
    fun cut(lum: DoubleArray, w: Int, h: Int): ByteArray {
        val out = ByteArray(w * h)
        for (i in 0 until w * h) if (lum[i] < 128) out[i] = 1
        return out
    }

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

    // Von B

    // Direct binary search for a thermal head, as dither.js's vonB: the
    // squared error between the dots and the photo as Näsänen's eye sees
    // them at 203 dpi and 30 cm, scored on square dots (0.8) and on dots that
    // darken each white edge-neighbour by 0.05 (0.2), against a sharpened
    // target with a soft knee near white and black. Floyd–Steinberg seeds it;
    // toggles and swaps, VB_ANNEAL passes against a falling, hashed bar, then
    // greedy until nothing pays. Tables use sqrt and division only, both
    // exact in IEEE arithmetic, and the eye is rounded to six decimals.

    private const val VB_A = 1.288497
    private const val VB_EYE = 5
    private const val VB_R = 2 * VB_EYE
    private const val VB_SIDE = 2 * VB_R + 1
    private const val VB_GAIN = 0.05
    private const val VB_W1 = 0.8
    private const val VB_W2 = 0.2
    private const val VB_SHARPEN = 0.5
    private val VB_BLUR = doubleArrayOf(0.569844, 0.2054, 0.009619, 0.000059)
    private const val VB_FLOOR = 0.005
    private const val VB_KNEE = 0.005
    private const val VB_CONSERVE = 0.06
    private const val VB_ANNEAL = 6
    private const val VB_TEMP = 0.07
    private const val VB_PASSES = 40
    private const val VB_B = 16
    private const val VB_KR = VB_R + 1
    private const val VB_KS = 2 * VB_KR + 1

    /** Edge neighbours, dy, dx pairs: right, left, down, up. */
    private val VB_NB = intArrayOf(0, 1, 0, -1, 1, 0, -1, 0)

    private val VB_EYE_H: DoubleArray = run {
        val n = VB_EYE
        val s = 2 * n + 1
        val h = DoubleArray(s * s)
        for (dy in -n..n) {
            for (dx in -n..n) {
                val r2 = dy * dy + dx * dx
                val r = sqrt(r2.toDouble())
                val taper = minOf(1.0, maxOf(0.0, n + 1 - r))
                val d = VB_A * VB_A + r2
                h[(dy + n) * s + dx + n] = taper / (d * sqrt(d))
            }
        }
        val top = h[n * s + n]
        for (i in 0 until s * s) h[i] = jsRound((h[i] / top) * 1e6) / 1e6
        h
    }

    private val VB_C0: Double = run {
        var s = 0.0
        for (v in VB_EYE_H) s += v * v
        s
    }

    private val VB_C: DoubleArray = run {
        val n = VB_EYE
        val s = 2 * n + 1
        val h = VB_EYE_H
        val c = DoubleArray(VB_SIDE * VB_SIDE)
        for (oy in -VB_R..VB_R) {
            for (ox in -VB_R..VB_R) {
                var acc = 0.0
                for (y in -n..n) {
                    val y2 = y + oy
                    if (y2 < -n || y2 > n) continue
                    for (x in -n..n) {
                        val x2 = x + ox
                        if (x2 < -n || x2 > n) continue
                        acc += h[(y + n) * s + x + n] * h[(y2 + n) * s + x2 + n]
                    }
                }
                c[(oy + VB_R) * VB_SIDE + ox + VB_R] = acc
            }
        }
        for (i in c.indices) c[i] = c[i] / VB_C0
        c
    }

    private fun vbC(dy: Int, dx: Int): Double =
        if (dy < -VB_R || dy > VB_R || dx < -VB_R || dx > VB_R) 0.0 else VB_C[(dy + VB_R) * VB_SIDE + dx + VB_R]

    /** VB_C on VB_K's grid, zero at the rim. */
    private val VB_CK: DoubleArray = run {
        val k = DoubleArray(VB_KS * VB_KS)
        for (dy in -VB_R..VB_R) {
            for (dx in -VB_R..VB_R) k[(dy + VB_KR) * VB_KS + dx + VB_KR] = VB_C[(dy + VB_R) * VB_SIDE + dx + VB_R]
        }
        k
    }

    /**
     * A toggle's footprint on the gain printer by its edge neighbours, m =
     * white × 5 + black: VB_K[m] is the footprint convolved with VB_C,
     * VB_FCF[m] its own energy.
     */
    private val VB_K: Array<DoubleArray>
    private val VB_FCF = DoubleArray(80)

    init {
        VB_K = Array(80) { m ->
            val white = m / 5
            val black = m % 5
            val py = mutableListOf(0)
            val px = mutableListOf(0)
            val pf = mutableListOf(1 - VB_GAIN * black)
            for (k in 0 until 4) {
                if (white and (1 shl k) != 0) {
                    py += VB_NB[2 * k]
                    px += VB_NB[2 * k + 1]
                    pf += VB_GAIN
                }
            }
            val k = DoubleArray(VB_KS * VB_KS)
            for (dy in -VB_KR..VB_KR) {
                for (dx in -VB_KR..VB_KR) {
                    var acc = 0.0
                    for (p in py.indices) acc += pf[p] * vbC(dy - py[p], dx - px[p])
                    k[(dy + VB_KR) * VB_KS + dx + VB_KR] = acc
                }
            }
            var e = 0.0
            for (p in py.indices) e += pf[p] * k[(py[p] + VB_KR) * VB_KS + px[p] + VB_KR]
            VB_FCF[m] = e
            k
        }
    }

    /** Box mean over (2r + 1)² with edges repeated: rows, then columns. */
    private fun vbBox(a: DoubleArray, w: Int, h: Int, r: Int): DoubleArray {
        val tmp = DoubleArray(w * h)
        val out = DoubleArray(w * h)
        val k = 1.0 / (2 * r + 1)
        for (y in 0 until h) {
            for (x in 0 until w) {
                var s = 0.0
                for (d in -r..r) s += a[y * w + minOf(w - 1, maxOf(0, x + d))]
                tmp[y * w + x] = s * k
            }
        }
        for (y in 0 until h) {
            for (x in 0 until w) {
                var s = 0.0
                for (d in -r..r) s += tmp[minOf(h - 1, maxOf(0, y + d)) * w + x]
                out[y * w + x] = s * k
            }
        }
        return out
    }

    /** Whether the photo holds anything near an extreme, 0..1; a is the distance from it. */
    private fun vbPresent(a: DoubleArray, w: Int, h: Int): DoubleArray {
        val n = w * h
        val hi = DoubleArray(n)
        val lo = DoubleArray(n)
        for (y in 0 until h) {
            for (x in 0 until w) {
                var mx = -1.0
                var mn = 2.0
                for (d in -2..2) {
                    val v = a[y * w + minOf(w - 1, maxOf(0, x + d))]
                    if (v > mx) mx = v
                    if (v < mn) mn = v
                }
                hi[y * w + x] = mx
                lo[y * w + x] = mn
            }
        }
        val wt = DoubleArray(n)
        for (y in 0 until h) {
            for (x in 0 until w) {
                var mx = -1.0
                var mn = 2.0
                for (d in -2..2) {
                    val j = minOf(h - 1, maxOf(0, y + d)) * w + x
                    if (hi[j] > mx) mx = hi[j]
                    if (lo[j] < mn) mn = lo[j]
                }
                val i = y * w + x
                if (a[i] < 0.25 && mx - mn < 0.2) wt[i] = 1.0
            }
        }
        val b = vbBox(a, w, h, 1)
        val wb = DoubleArray(n)
        val wbb = DoubleArray(n)
        for (i in 0 until n) {
            wb[i] = wt[i] * b[i]
            wbb[i] = wt[i] * b[i] * b[i]
        }
        val gw = vbBox(wt, w, h, 7)
        val m1 = vbBox(wb, w, h, 7)
        val m2 = vbBox(wbb, w, h, 7)
        val out = DoubleArray(n)
        for (i in 0 until n) {
            if (gw[i] <= 0.02) continue
            val mu = m1[i] / gw[i]
            val v = maxOf(0.0, m2[i] / gw[i] - mu * mu)
            val q = minOf(1.0, maxOf(0.0, (mu + 2 * sqrt(v) - 0.003) / 0.007))
            out[i] = q * q * (3 - 2 * q)
        }
        return out
    }

    /** softplus as a parabola between -1 and 1: no exp(). */
    private fun vbSoft(x: Double): Double = when {
        x <= -1 -> 0.0
        x >= 1 -> x
        else -> ((x + 1) * (x + 1)) / 4
    }

    /** The target darkness 0..1: an unsharp mask, then the knee. */
    private fun vbTarget(lum: DoubleArray, w: Int, h: Int): DoubleArray {
        val n = w * h
        val t0 = DoubleArray(n)
        for (i in 0 until n) t0[i] = 1 - lum[i] / 255
        val r = VB_BLUR.size - 1
        val tmp = DoubleArray(n)
        for (y in 0 until h) {
            for (x in 0 until w) {
                var s = VB_BLUR[0] * t0[y * w + x]
                for (d in 1..r) s += VB_BLUR[d] * (t0[y * w + maxOf(0, x - d)] + t0[y * w + minOf(w - 1, x + d)])
                tmp[y * w + x] = s
            }
        }
        val s = DoubleArray(n)
        for (y in 0 until h) {
            for (x in 0 until w) {
                var b = VB_BLUR[0] * tmp[y * w + x]
                for (d in 1..r) b += VB_BLUR[d] * (tmp[maxOf(0, y - d) * w + x] + tmp[minOf(h - 1, y + d) * w + x])
                val i = y * w + x
                s[i] = t0[i] + VB_SHARPEN * (t0[i] - b)
            }
        }
        val light = vbPresent(t0, w, h)
        val inv = DoubleArray(n)
        for (i in 0 until n) inv[i] = 1 - t0[i]
        val dark = vbPresent(inv, w, h)
        val lo = VB_FLOOR
        val hi = 1 - VB_FLOOR
        val b = VB_KNEE
        val t = DoubleArray(n)
        for (i in 0 until n) {
            val m = if (s[i] < 0.5) light[i] else dark[i]
            val c = minOf(1.0, maxOf(0.0, s[i]))
            var y = lo + b * vbSoft((s[i] - lo) / b)
            y = hi - b * vbSoft((hi - y) / b)
            t[i] = (1 - m) * c + m * y
        }
        return t
    }

    /** An integer hash of (x, y, pass) to 0..255, its top byte. Int wraps as Math.imul. */
    private fun vbHash(x: Int, y: Int, pass: Int): Int {
        var v = x * 374761393 + y * 668265263 + (pass + 1) * -2048144777
        v = (v xor (v ushr 13)) * 1274126177
        v = v xor (v ushr 16)
        return (v ushr 24) and 255
    }

    private fun vonB(lum: DoubleArray, w: Int, h: Int): ByteArray {
        val n = w * h
        val t = vbTarget(lum, w, h)
        val seed = DoubleArray(n)
        for (i in 0 until n) seed[i] = 255 - 255 * t[i]
        val out = diffuse(seed, w, h, FLOYD, 16)
        // Near the ends only swaps.
        val keep = BooleanArray(n)
        for (i in 0 until n) if (t[i] > 0 && t[i] < 1 && (t[i] < VB_CONSERVE || t[i] > 1 - VB_CONSERVE)) keep[i] = true
        // Each printer's error filtered by VB_C: f1 square dots, f2 gain.
        val e1 = DoubleArray(n)
        val e2 = DoubleArray(n)
        for (y in 0 until h) {
            for (x in 0 until w) {
                val i = y * w + x
                e1[i] = out[i] - t[i]
                var k = 0
                if (out[i].toInt() == 0) {
                    if (x + 1 < w && out[i + 1].toInt() != 0) k++
                    if (x > 0 && out[i - 1].toInt() != 0) k++
                    if (y + 1 < h && out[i + w].toInt() != 0) k++
                    if (y > 0 && out[i - w].toInt() != 0) k++
                }
                e2[i] = e1[i] + VB_GAIN * k
            }
        }
        val e = VB_EYE
        val es = 2 * e + 1
        val hh = VB_EYE_H
        val pw = w + 2 * e
        val ph = h + 2 * e
        val m1 = DoubleArray(pw * ph)
        val m2 = DoubleArray(pw * ph)
        for (y in 0 until ph) {
            val ky0 = if (y - 2 * e < 0) 2 * e - y else 0
            val ky1 = if (y >= h) h - 1 - y + 2 * e else 2 * e
            for (x in 0 until pw) {
                val kx0 = if (x - 2 * e < 0) 2 * e - x else 0
                val kx1 = if (x >= w) w - 1 - x + 2 * e else 2 * e
                var a1 = 0.0
                var a2 = 0.0
                var ky = ky0
                while (ky <= ky1) {
                    val row = (y - 2 * e + ky) * w + x - 2 * e
                    val hrow = ky * es
                    var kx = kx0
                    while (kx <= kx1) {
                        val c = hh[hrow + kx]
                        a1 += c * e1[row + kx]
                        a2 += c * e2[row + kx]
                        kx++
                    }
                    ky++
                }
                m1[y * pw + x] = a1
                m2[y * pw + x] = a2
            }
        }
        val f1 = DoubleArray(n)
        val f2 = DoubleArray(n)
        for (y in 0 until h) {
            for (x in 0 until w) {
                var a1 = 0.0
                var a2 = 0.0
                for (ky in 0 until es) {
                    val row = (y + ky) * pw + x
                    val hrow = ky * es
                    for (kx in 0 until es) {
                        val c = hh[hrow + kx]
                        a1 += c * m1[row + kx]
                        a2 += c * m2[row + kx]
                    }
                }
                f1[y * w + x] = a1 / VB_C0
                f2[y * w + x] = a2 / VB_C0
            }
        }
        fun dot(i: Int): Boolean = out[i].toInt() != 0
        // The footprint index of pixel i at (y, x): white × 5 + black.
        fun mask(i: Int, y: Int, x: Int): Int {
            var white = 0
            var black = 0
            if (x + 1 < w) {
                if (dot(i + 1)) black++ else white = white or 1
            }
            if (x > 0) {
                if (dot(i - 1)) black++ else white = white or 2
            }
            if (y + 1 < h) {
                if (dot(i + w)) black++ else white = white or 4
            }
            if (y > 0) {
                if (dot(i - w)) black++ else white = white or 8
            }
            return white * 5 + black
        }
        // f2 at (qy, qx), plus a × kp centred on (py, px).
        fun f2at(qy: Int, qx: Int, a: Int, py: Int, px: Int, kp: DoubleArray): Double =
            f2[qy * w + qx] + a * kp[(qy - py + VB_KR) * VB_KS + qx - px + VB_KR]
        // A footprint's sum over f2, f2 moved by a × kp at (py, px).
        fun dot2(y: Int, x: Int, m: Int, a: Int, py: Int, px: Int, kp: DoubleArray): Double {
            val white = m / 5
            val black = m - 5 * white
            var s = (1 - VB_GAIN * black) * f2at(y, x, a, py, px, kp)
            if (white and 1 != 0) s += VB_GAIN * f2at(y, x + 1, a, py, px, kp)
            if (white and 2 != 0) s += VB_GAIN * f2at(y, x - 1, a, py, px, kp)
            if (white and 4 != 0) s += VB_GAIN * f2at(y + 1, x, a, py, px, kp)
            if (white and 8 != 0) s += VB_GAIN * f2at(y - 1, x, a, py, px, kp)
            return s
        }
        fun stamp(y: Int, x: Int, a: Int, m: Int) {
            val k = VB_K[m]
            val y0 = maxOf(0, y - VB_KR)
            val y1 = minOf(h - 1, y + VB_KR)
            val x0 = maxOf(0, x - VB_KR)
            val x1 = minOf(w - 1, x + VB_KR)
            for (qy in y0..y1) {
                val krow = (qy - y + VB_KR) * VB_KS - x + VB_KR
                val row = qy * w
                for (qx in x0..x1) {
                    f2[row + qx] += a * k[krow + qx]
                    f1[row + qx] += a * VB_CK[krow + qx]
                }
            }
        }
        // Blocks of VB_B × VB_B dots, searched again only near a change.
        val bw = (w + VB_B - 1) / VB_B
        val bh = (h + VB_B - 1) / VB_B
        var dirty = BooleanArray(bw * bh) { true }
        var next = BooleanArray(bw * bh)
        val reach = (VB_KR + 2 + VB_B - 1) / VB_B
        fun touch(y: Int, x: Int) {
            val by = y / VB_B
            val bx = x / VB_B
            for (j in by - reach..by + reach) {
                if (j < 0 || j >= bh) continue
                for (k in bx - reach..bx + reach) if (k >= 0 && k < bw) next[j * bw + k] = true
            }
        }
        val k0 = VB_K[0]
        for (pass in 0 until VB_ANNEAL + VB_PASSES) {
            val temp = if (pass < VB_ANNEAL) VB_TEMP * (1 - pass.toDouble() / VB_ANNEAL) else 0.0
            var changed = 0
            for (by in 0 until bh) {
                for (bx in 0 until bw) {
                    if (!dirty[by * bw + bx]) continue
                    val yEnd = minOf(h, by * VB_B + VB_B)
                    val xEnd = minOf(w, bx * VB_B + VB_B)
                    for (y in by * VB_B until yEnd) {
                        for (x in bx * VB_B until xEnd) {
                            val i = y * w + x
                            val a = if (dot(i)) -1 else 1
                            val mp = mask(i, y, x)
                            val kp = VB_K[mp]
                            val dp = VB_W1 * (2 * a * f1[i] + 1) + VB_W2 * (2 * a * dot2(y, x, mp, 0, y, x, k0) + VB_FCF[mp])
                            var best = if (keep[i]) Double.POSITIVE_INFINITY else dp
                            var sy = 0
                            var sx = 0
                            var swap = false
                            out[i] = (out[i].toInt() xor 1).toByte()
                            for (dy in -1..1) {
                                val ry = y + dy
                                if (ry < 0 || ry >= h) continue
                                for (dx in -1..1) {
                                    val rx = x + dx
                                    if ((dy == 0 && dx == 0) || rx < 0 || rx >= w) continue
                                    val j = ry * w + rx
                                    // out[i] is flipped, so a dot of the other colour now matches it.
                                    if (out[j] != out[i]) continue
                                    val mr = mask(j, ry, rx)
                                    val f1r = f1[j] + a * VB_C[(dy + VB_R) * VB_SIDE + dx + VB_R]
                                    val d = dp + VB_W1 * (-2 * a * f1r + 1) + VB_W2 * (-2 * a * dot2(ry, rx, mr, a, y, x, kp) + VB_FCF[mr])
                                    if (d < best) {
                                        best = d
                                        sy = dy
                                        sx = dx
                                        swap = true
                                    }
                                }
                            }
                            out[i] = (out[i].toInt() xor 1).toByte()
                            val bar = if (temp > 0) temp * ((vbHash(x, y, pass) + 0.5) / 128) else -1e-9
                            if (best < bar) {
                                changed++
                                out[i] = (out[i].toInt() xor 1).toByte()
                                stamp(y, x, a, mp)
                                touch(y, x)
                                if (swap) {
                                    val ry = y + sy
                                    val rx = x + sx
                                    val j = ry * w + rx
                                    val mr = mask(j, ry, rx)
                                    out[j] = (out[j].toInt() xor 1).toByte()
                                    stamp(ry, rx, -a, mr)
                                }
                            }
                        }
                    }
                }
            }
            if (changed == 0 && pass >= VB_ANNEAL) break
            if (pass + 1 < VB_ANNEAL) {
                dirty.fill(true)
                next.fill(false)
            } else {
                val done = dirty
                dirty = next
                next = done
                next.fill(false)
            }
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

    private fun method1(lum: DoubleArray, w: Int, h: Int, method: Method): ByteArray = when (method) {
        Method.DBS -> dbs(lum, w, h)
        Method.FLOYD_STEINBERG -> diffuse(lum, w, h, FLOYD, 16)
        Method.BAYER -> threshold(lum, w, h, BAYER, 8)
        Method.HALFTONE -> threshold(lum, w, h, HALFTONE, 8)
        Method.THRESHOLD -> cut(lum, w, h)
        Method.ATKINSON -> diffuse(lum, w, h, ATKINSON, 8)
        Method.VON_B -> vonB(lum, w, h)
    }

    // Entry points

    /**
     * [lum]: luminance 0..255 per pixel, row by row. Returns one byte per
     * pixel, 1 for a black dot. Options apply in this order: levels,
     * contrast. [lum] is not changed; they work on a copy.
     */
    fun dither(lum: DoubleArray, width: Int, height: Int, method: Method, levels: Boolean, contrast: Boolean): ByteArray {
        val l = lum.copyOf()
        if (levels) levels(l)
        if (contrast) crush(l)
        return method1(l, width, height, method)
    }

    fun dither(lum: DoubleArray, width: Int, height: Int, choice: Choice): ByteArray =
        dither(lum, width, height, choice.method, choice.levels, choice.contrast)

    /** The renderer's luminance of an ARGB pixel. */
    fun luminance(argb: Int): Double =
        0.2126 * ((argb shr 16) and 0xFF) + 0.7152 * ((argb shr 8) and 0xFF) + 0.0722 * (argb and 0xFF)

    /** [image] drawn [width] pixels wide on white, as luminance. */
    fun gray(image: Bitmap, width: Int = PREVIEW_DOTS): Gray {
        val height = rows(image.width, image.height, width)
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
