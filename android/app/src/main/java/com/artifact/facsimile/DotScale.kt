package com.artifact.facsimile

import kotlin.math.ceil
import kotlin.math.roundToInt

/**
 * A bitmap [dots] wide shown [widthPx] device pixels wide: it fills the width it has and is
 * smoothed, since a dot is seldom a whole number of pixels.
 */
data class DotFit(val dots: Int, val widthPx: Int) {
    /** Device pixels per dot. */
    val scale: Float get() = widthPx.toFloat() / maxOf(1, dots)

    /** Device pixels for [rows] rows of dots. */
    fun px(rows: Int): Int = (rows * scale).roundToInt()
}

/**
 * Where the widget draws the latest fax in a box of [boxWidth] x [boxHeight]
 * device pixels: one torn piece of paper set in [inset] from the edges, the
 * same one 384-dot picture at every size.
 *
 * - The sheet is scaled to the width inside the inset, smoothed.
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
) {
    companion object {
        fun of(
            boxWidth: Int,
            boxHeight: Int,
            sourceWidth: Int,
            sourceHeight: Int?,
            inset: Int = 0,
            head: Int = 0,
        ): WidgetFit {
            val pieceWidth = maxOf(0, boxWidth - 2 * inset)
            val scale = pieceWidth.toDouble() / maxOf(sourceWidth, 1) // device pixels per source pixel
            val imageHeight = sourceHeight?.let { (it * scale).roundToInt() }
            val inside = boxHeight - 2 * inset
            val whole = imageHeight?.let { it + 2 * head } ?: inside
            val fits = whole <= inside
            val pieceHeight = maxOf(0, if (fits) whole else boxHeight - inset)
            val shownImage = if (imageHeight == null) 0 else minOf(imageHeight, maxOf(0, pieceHeight - head))
            val sourceRows = if (sourceHeight == null) 0 else minOf(sourceHeight, ceil(shownImage / scale - 1e-6).toInt())
            return WidgetFit(
                pieceX = (boxWidth - pieceWidth) / 2,
                pieceY = if (fits) (boxHeight - pieceHeight) / 2 else inset,
                pieceWidth = pieceWidth,
                pieceHeight = pieceHeight,
                imageHeight = shownImage,
                sourceRows = sourceRows,
                fits = fits,
            )
        }
    }
}
