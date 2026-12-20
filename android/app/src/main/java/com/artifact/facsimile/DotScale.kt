package com.artifact.facsimile

import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.roundToInt

/** Whole device pixels per dot, so a 1-bit sheet stays hard. */
object DotScale {
    /** The largest whole number of device pixels per dot with [dots] fitting in [widthPx]; null when not even one fits. */
    fun pixelsPerDot(widthPx: Float, dots: Int): Int? {
        if (widthPx <= 0f || dots <= 0) return null
        val k = floor(widthPx / dots).toInt()
        return if (k >= 1) k else null
    }

    /**
     * Where a bitmap [dots] wide sits in a box [availablePx] device pixels wide: [DotFit.pixelsPerDot]
     * whole pixels per dot (the largest that fits), [DotFit.widthPx] = dots x that, centred at a whole
     * pixel [DotFit.offsetPx]. When not even one pixel per dot fits, the bitmap fills the box, scaled down
     * ([DotFit.pixelsPerDot] null).
     */
    fun fit(availablePx: Int, dots: Int): DotFit {
        val d = maxOf(1, dots)
        val room = maxOf(0, availablePx)
        val k = pixelsPerDot(room.toFloat(), d)
        val width = if (k != null) d * k else room
        return DotFit(d, k, width, (room - width) / 2)
    }
}

/** A bitmap [dots] wide shown [widthPx] device pixels wide, [offsetPx] in from the box's left edge ([DotScale.fit]). */
data class DotFit(val dots: Int, val pixelsPerDot: Int?, val widthPx: Int, val offsetPx: Int) {
    /** Device pixels per dot: whole unless the box is narrower than the dots. */
    val scale: Float get() = pixelsPerDot?.toFloat() ?: (widthPx.toFloat() / dots)

    /** Device pixels for [rows] whole rows of dots: rows x [pixelsPerDot], so each row is the same height. */
    fun px(rows: Int): Int = pixelsPerDot?.let { rows * it } ?: (rows * scale).roundToInt()
}

/**
 * Where the widget draws the latest fax in a box of [boxWidth] x [boxHeight]
 * device pixels: one torn piece of paper set in [inset] from the edges, the
 * same one 384-dot picture at every size.
 *
 * - The dot scale comes from the width inside the inset: the largest whole
 *   number of pixels per dot that fits, centred, no smoothing; when not even
 *   one fits, the sheet is scaled down to that width and smoothed.
 * - [head] blank pixels lie above (and, when the sheet fits, below) the print.
 * - A sheet that fits ends in a torn edge ([fits]) and is centred vertically;
 *   a longer one starts at the top inset and runs off the bottom of the widget. Blank paper (no fax) fills the inset.
 * - [sourceRows] is how many rows of the source show, so the bitmap handed to
 *   RemoteViews holds only what is visible.
 */
data class WidgetFit(
    val pieceX: Int,
    val pieceY: Int,
    val pieceWidth: Int,
    val pieceHeight: Int,
    val imageHeight: Int,
    val sourceRows: Int,
    val fits: Boolean,
    val smooth: Boolean,
    val pixelsPerDot: Int?,
) {
    companion object {
        fun of(
            boxWidth: Int,
            boxHeight: Int,
            sourceWidth: Int,
            sourceHeight: Int?,
            dots: Int = 384,
            inset: Int = 0,
            head: Int = 0,
        ): WidgetFit {
            val room = maxOf(0, boxWidth - 2 * inset)
            val k = DotScale.pixelsPerDot(room.toFloat(), dots)
            val pieceWidth = if (k != null) dots * k else room
            val scale = pieceWidth.toDouble() / maxOf(sourceWidth, 1) // device pixels per source pixel
            val imageHeight = sourceHeight?.let { (it * scale).roundToInt() }
            val inside = boxHeight - 2 * inset
            val whole = imageHeight?.let { it + 2 * head } ?: inside
            val fits = whole <= inside
            val pieceHeight = maxOf(0, if (fits) whole else boxHeight - inset)
            val shownImage = if (imageHeight == null) 0 else minOf(imageHeight, maxOf(0, pieceHeight - head))
            val sourceRows = if (sourceHeight == null) 0 else minOf(sourceHeight, ceil(shownImage / scale).toInt())
            return WidgetFit(
                pieceX = (boxWidth - pieceWidth) / 2,
                pieceY = if (fits) (boxHeight - pieceHeight) / 2 else inset,
                pieceWidth = pieceWidth,
                pieceHeight = pieceHeight,
                imageHeight = shownImage,
                sourceRows = sourceRows,
                fits = fits,
                smooth = k == null,
                pixelsPerDot = k,
            )
        }
    }
}
