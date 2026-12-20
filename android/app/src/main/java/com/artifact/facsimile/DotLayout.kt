package com.artifact.facsimile

import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.Constraints

/**
 * Lays the content out [DotFit.widthPx] device pixels wide, [DotFit.offsetPx] in from the left of
 * the full width it is given, so a dot bitmap drawn edge to edge in it lands one dot per whole
 * [DotFit.pixelsPerDot] pixels, on a whole-pixel origin. Sized in pixels, not dp, so nothing is lost
 * converting back. [heightPx] fixes the height too (rows x pixels per dot); null takes the content's.
 */
fun Modifier.dotFit(fit: DotFit, heightPx: Int? = null): Modifier = layout { measurable, constraints ->
    val placeable = measurable.measure(
        Constraints(
            minWidth = fit.widthPx,
            maxWidth = fit.widthPx,
            minHeight = heightPx ?: 0,
            maxHeight = heightPx ?: constraints.maxHeight,
        ),
    )
    val outer = if (constraints.hasBoundedWidth) maxOf(constraints.maxWidth, fit.widthPx) else fit.widthPx + 2 * fit.offsetPx
    layout(outer, placeable.height) { placeable.place(fit.offsetPx, 0) }
}

/** Exactly [heightPx] device pixels tall, the width as given. */
fun Modifier.heightPx(heightPx: Int): Modifier = layout { measurable, constraints ->
    val h = maxOf(0, heightPx)
    val placeable = measurable.measure(constraints.copy(minHeight = h, maxHeight = h))
    layout(placeable.width, h) { placeable.place(0, 0) }
}
