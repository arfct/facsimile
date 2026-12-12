package com.artifact.facsimile

import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection

/**
 * A piece of paper torn off the roll on the printer's tear bar: even teeth
 * (5 wide, 3 deep) along the top, the bottom, or both. The teeth of a bottom
 * edge fit those of the top edge of the piece below it. The same outline as
 * TornPaper in ios/Shared/FaxSheetView.swift.
 */
object TornPaper {
    const val TOOTH_DP = 5f
    const val DEPTH_DP = 3f

    /** The outline's corners, clockwise from the top left, in the units of [width] and [height]. */
    fun outline(width: Float, height: Float, top: Boolean, bottom: Boolean, tooth: Float, depth: Float): List<Pair<Float, Float>> {
        // Teeth as offsets from an edge's outer line: 0 at a point, 1 in a notch.
        val teeth = mutableListOf(0f to 1f)
        var x = 0f
        while (x < width) {
            teeth += minOf(width, x + tooth / 2) to 0f
            teeth += minOf(width, x + tooth) to 1f
            x += tooth
        }
        val points = mutableListOf<Pair<Float, Float>>()
        if (top) {
            points += 0f to depth
            for ((tx, notch) in teeth.drop(1)) points += tx to notch * depth
        } else {
            points += 0f to 0f
            points += width to 0f
        }
        if (bottom) {
            for ((tx, notch) in teeth.reversed()) points += tx to height - depth + notch * depth
        } else {
            points += width to height
            points += 0f to height
        }
        return points
    }

    /** As an android.graphics.Path, for the widget's picture. */
    fun androidPath(width: Float, height: Float, top: Boolean, bottom: Boolean, density: Float): android.graphics.Path {
        val p = android.graphics.Path()
        outline(width, height, top, bottom, TOOTH_DP * density, DEPTH_DP * density).forEachIndexed { i, (x, y) ->
            if (i == 0) p.moveTo(x, y) else p.lineTo(x, y)
        }
        p.close()
        return p
    }
}

/** [TornPaper] as a Compose shape, for the roll. */
class TornPaperShape(private val top: Boolean, private val bottom: Boolean) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline {
        val p = Path()
        val tooth = TornPaper.TOOTH_DP * density.density
        val depth = TornPaper.DEPTH_DP * density.density
        TornPaper.outline(size.width, size.height, top, bottom, tooth, depth).forEachIndexed { i, (x, y) ->
            if (i == 0) p.moveTo(x, y) else p.lineTo(x, y)
        }
        p.close()
        return Outline.Generic(p)
    }

    override fun equals(other: Any?): Boolean = other is TornPaperShape && other.top == top && other.bottom == bottom

    override fun hashCode(): Int = (if (top) 2 else 0) + (if (bottom) 1 else 0)
}
