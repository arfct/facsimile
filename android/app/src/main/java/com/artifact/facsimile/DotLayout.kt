package com.artifact.facsimile

import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.layout

/** Exactly [heightPx] device pixels tall, the width as given. */
fun Modifier.heightPx(heightPx: Int): Modifier = layout { measurable, constraints ->
    val h = maxOf(0, heightPx)
    val placeable = measurable.measure(constraints.copy(minHeight = h, maxHeight = h))
    layout(placeable.width, h) { placeable.place(0, 0) }
}
