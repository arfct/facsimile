package com.artifact.facsimile

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.floor
import kotlin.math.roundToInt

/** A sticker being carried from the drawer to the sheet. */
class StickerLift(private val board: MarksBoard, private val frame: SheetFrame, private val isAttached: () -> Boolean) {
    /** [at] is its middle in the window, and [place] the same on the sheet, null when it is not over it. */
    class Lifted(val sticker: Sticker, val at: Offset, val place: Offset?, val paper: Float)

    var lifted by mutableStateOf<Lifted?>(null)
        private set

    fun move(sticker: Sticker, at: Offset) {
        lifted = Lifted(sticker, at, frame.inWindow(at, ends = isAttached()), frame.width)
    }

    /** Lets it go: on the sheet where it is, or back in the drawer. */
    fun drop() {
        lifted?.let { l -> l.place?.let { board.drop(l.sticker, it.x, it.y) } }
        lifted = null
    }

    fun cancel() {
        lifted = null
    }
}

/** Draws the sticker being carried over everything, as large as it goes on. */
fun Modifier.carries(lift: StickerLift): Modifier = composed {
    var root by remember { mutableStateOf<LayoutCoordinates?>(null) }
    onPlaced { root = it }.drawWithContent {
        drawContent()
        val l = lift.lifted ?: return@drawWithContent
        val middle = root?.takeIf { it.isAttached }?.windowToLocal(l.at) ?: return@drawWithContent
        val width = l.sticker.width * l.paper
        val size = IntSize(width.roundToInt(), (width * l.sticker.ratio).roundToInt())
        drawImage(
            StickerImages.of(l.sticker),
            dstOffset = IntOffset((middle.x - size.width / 2f).roundToInt(), (middle.y - size.height / 2f).roundToInt()),
            dstSize = size,
            alpha = if (l.place == null) 0.6f else 1f,
            filterQuality = FilterQuality.None,
        )
    }
}

/**
 * STICKERS, under the sheet: a tap puts one on the middle of what is showing ([onPick]), and one
 * held lifts off and goes where it is let go. A finger that moves at once scrolls the drawer.
 */
@Composable
fun StickerDrawer(stickers: List<Sticker>, lift: StickerLift, modifier: Modifier = Modifier, onPick: (Sticker) -> Unit) {
    val base = LocalViewConfiguration.current
    val quick = remember(base) {
        object : ViewConfiguration by base {
            override val longPressTimeoutMillis = 200L
        }
    }
    CompositionLocalProvider(LocalViewConfiguration provides quick) {
        // White: the paper they go on, in either theme.
        LazyVerticalGrid(
            GridCells.Adaptive(72.dp),
            modifier.fillMaxWidth().background(Color.White).semantics { contentDescription = "STICKER DRAWER" },
            contentPadding = PaddingValues(8.dp),
        ) {
            items(stickers, key = { it.id }) { StickerCell(it, lift, onPick) }
        }
    }
}

@Composable
private fun StickerCell(sticker: Sticker, lift: StickerLift, onPick: (Sticker) -> Unit) {
    val image by produceState<ImageBitmap?>(null, sticker) { value = withContext(Dispatchers.IO) { StickerImages.of(sticker) } }
    val haptics = LocalHapticFeedback.current
    val pick by rememberUpdatedState(onPick)
    var cell by remember { mutableStateOf<LayoutCoordinates?>(null) }
    Box(
        Modifier
            .height(76.dp)
            .onPlaced { cell = it }
            .clickable(role = Role.Button) { pick(sticker) }
            .pointerInput(sticker, lift) {
                // Over the finger, so that it is seen.
                fun carry(position: Offset) {
                    cell?.takeIf { it.isAttached }?.let { lift.move(sticker, it.localToWindow(position) - Offset(0f, 36.dp.toPx())) }
                }
                detectDragGesturesAfterLongPress(
                    onDragStart = {
                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                        carry(it)
                    },
                    onDragEnd = lift::drop,
                    onDragCancel = lift::cancel,
                ) { change, _ -> carry(change.position) }
            }
            .semantics { contentDescription = sticker.name },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.size(60.dp)) {
            val art = image ?: return@Canvas
            // Each of its pixels the same whole number of the screen's, where it fits.
            val fit = minOf(size.width / art.width, size.height / art.height)
            val scale = if (fit >= 1) floor(fit) else fit
            val dst = IntSize((art.width * scale).roundToInt(), (art.height * scale).roundToInt())
            drawImage(
                art,
                dstOffset = IntOffset(((size.width - dst.width) / 2).roundToInt(), ((size.height - dst.height) / 2).roundToInt()),
                dstSize = dst,
                alpha = if (lift.lifted?.sticker == sticker) 0.25f else 1f,
                filterQuality = FilterQuality.None,
            )
        }
    }
}
