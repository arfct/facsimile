package com.artifact.facsimile

import kotlin.math.roundToInt

/**
 * How an attached photo is cropped (docs/plans/2026-12-19-photo-crop.md):
 * its [ratio], and a rectangle in the source photo in fractions of its width
 * and height ([x], [y], [w], [h], each 0 to 1). The rectangle always has the
 * ratio's shape in pixels and lies inside the photo. A new photo's crop is
 * [ORIGINAL][Ratio.ORIGINAL] at zoom 1: the whole photo. Pure Kotlin, so the
 * math is tested on the JVM; the pixels are cut by [ImageScaler.cropped].
 */
data class PhotoCrop(
    val ratio: Ratio = Ratio.ORIGINAL,
    val x: Double = 0.0,
    val y: Double = 0.0,
    val w: Double = 1.0,
    val h: Double = 1.0,
) {
    /** The ratios, in the order the crop screen offers them; the first is a new photo's. */
    enum class Ratio(val label: String, private val across: Int, private val down: Int) {
        ORIGINAL("ORIGINAL", 0, 0),
        SQUARE("1:1", 1, 1),
        LANDSCAPE("4:3", 4, 3),
        PORTRAIT("3:4", 3, 4),
        WIDE("16:9", 16, 9),
        TALL("9:16", 9, 16);

        /** Width over height in pixels, for a photo [width] × [height]. */
        fun aspect(width: Int, height: Int): Double =
            if (this == ORIGINAL) maxOf(1, width).toDouble() / maxOf(1, height) else across.toDouble() / down

        companion object {
            /** A ratio by its label (`1:1`, `original`, …), for the launch extras. */
            fun of(label: String?): Ratio? = label?.let { l -> entries.firstOrNull { it.label.equals(l.trim(), ignoreCase = true) || it.name.equals(l.trim(), ignoreCase = true) } }
        }
    }

    val centreX: Double get() = x + w / 2
    val centreY: Double get() = y + h / 2

    /** How far in: 1 is the largest rectangle of the ratio that fits, 3 a third of it. */
    fun zoom(width: Int, height: Int): Double {
        val (fw, _) = fit(ratio, width, height)
        return (fw / w).coerceIn(MIN_ZOOM, MAX_ZOOM)
    }

    /** This crop at [zoom], keeping its centre, pulled back inside the photo. */
    fun zoomed(zoom: Double, width: Int, height: Int): PhotoCrop = of(ratio, zoom, centreX, centreY, width, height)

    /** This crop moved by [dx], [dy] (fractions of the photo), stopped at the photo's edges. */
    fun moved(dx: Double, dy: Double): PhotoCrop =
        copy(x = (x + dx).coerceIn(0.0, maxOf(0.0, 1 - w)), y = (y + dy).coerceIn(0.0, maxOf(0.0, 1 - h)))

    /** [ratio] in place of this one, keeping the centre and zoom, pulled back inside the photo. */
    fun withRatio(ratio: Ratio, width: Int, height: Int): PhotoCrop = of(ratio, zoom(width, height), centreX, centreY, width, height)

    /** The rectangle in whole pixels of a photo [width] × [height], at least one pixel and inside it. */
    fun pixels(width: Int, height: Int): IntRect {
        val left = (x * width).roundToInt().coerceIn(0, maxOf(0, width - 1))
        val top = (y * height).roundToInt().coerceIn(0, maxOf(0, height - 1))
        val right = ((x + w) * width).roundToInt().coerceIn(left + 1, maxOf(left + 1, width))
        val bottom = ((y + h) * height).roundToInt().coerceIn(top + 1, maxOf(top + 1, height))
        return IntRect(left, top, right, bottom)
    }

    /** Whether this is the whole photo: nothing to cut. */
    val isWhole: Boolean get() = x <= EPSILON && y <= EPSILON && w >= 1 - EPSILON && h >= 1 - EPSILON

    data class IntRect(val left: Int, val top: Int, val right: Int, val bottom: Int) {
        val width: Int get() = right - left
        val height: Int get() = bottom - top
    }

    companion object {
        const val MIN_ZOOM = 1.0
        const val MAX_ZOOM = 3.0
        private const val EPSILON = 1e-9

        /** The whole photo: `ORIGINAL` at zoom 1, where `RESET` returns. */
        val WHOLE = PhotoCrop()

        /**
         * The largest rectangle of [ratio] that fits in a photo [width] × [height],
         * as fractions of its width and height.
         */
        fun fit(ratio: Ratio, width: Int, height: Int): Pair<Double, Double> {
            val pw = maxOf(1, width).toDouble()
            val ph = maxOf(1, height).toDouble()
            val a = ratio.aspect(width, height)
            return if (pw / ph > a) (ph * a / pw) to 1.0 else 1.0 to (pw / a / ph)
        }

        /**
         * The crop of [ratio] at [zoom] (held to 1…3) centred on ([cx], [cy]) as far
         * as the photo allows: a centre too near an edge is pulled inside.
         */
        fun of(ratio: Ratio, zoom: Double, cx: Double, cy: Double, width: Int, height: Int): PhotoCrop {
            val z = zoom.coerceIn(MIN_ZOOM, MAX_ZOOM)
            val (fw, fh) = fit(ratio, width, height)
            val w = fw / z
            val h = fh / z
            val x = (cx - w / 2).coerceIn(0.0, maxOf(0.0, 1 - w))
            val y = (cy - h / 2).coerceIn(0.0, maxOf(0.0, 1 - h))
            return PhotoCrop(ratio, x, y, w, h)
        }

        /** The centred crop of [ratio] at [zoom]. */
        fun centred(ratio: Ratio, zoom: Double, width: Int, height: Int): PhotoCrop = of(ratio, zoom, 0.5, 0.5, width, height)
    }
}
