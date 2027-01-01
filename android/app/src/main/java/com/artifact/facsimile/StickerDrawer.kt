package com.artifact.facsimile

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.BottomSheetScaffold
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.SheetValue
import androidx.compose.material3.rememberBottomSheetScaffoldState
import androidx.compose.material3.rememberStandardBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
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
import kotlinx.coroutines.flow.first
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

    /** Lets it go: on the sheet where it is, or back in the drawer. Whether it went on. */
    fun drop(): Boolean {
        val l = lifted
        lifted = null
        val place = l?.place ?: return false
        board.drop(l.sticker, place.x, place.y)
        return true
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
 * STICKERS, a bottom sheet that scrolling takes to full height: a tap puts one on the middle of
 * what is showing ([onPick]), and one held lifts off and goes where it is let go. Either closes it
 * ([onClose]). A finger that moves at once scrolls.
 *
 * It is in the page's own window, not a dialog's, so a sticker is carried from one to the other.
 * Meanwhile it is out of sight but still there, as removing it would end the touch.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun StickerDrawer(stickers: List<Sticker>, lift: StickerLift, onPick: (Sticker) -> Unit, onClose: () -> Unit) {
    val base = LocalViewConfiguration.current
    val quick = remember(base) {
        object : ViewConfiguration by base {
            override val longPressTimeoutMillis = 200L
        }
    }
    val close by rememberUpdatedState(onClose)
    val sheet = rememberStandardBottomSheetState(initialValue = SheetValue.Hidden, skipHiddenState = false)
    LaunchedEffect(sheet) {
        sheet.partialExpand()
        snapshotFlow { sheet.currentValue }.first { it == SheetValue.Hidden }
        close()
    }
    val shown by animateFloatAsState(if (lift.lifted == null) 1f else 0f, tween(150), label = "drawer")
    Box(Modifier.fillMaxSize().graphicsLayer { alpha = shown }) {
        Box(Modifier.fillMaxSize().background(BottomSheetDefaults.ScrimColor))
        BottomSheetScaffold(
            scaffoldState = rememberBottomSheetScaffoldState(sheet),
            modifier = Modifier.statusBarsPadding(),
            sheetPeekHeight = 320.dp,
            // White: the paper they go on, in either theme.
            sheetContainerColor = Color.White,
            sheetContentColor = Color.Black,
            sheetDragHandle = { BottomSheetDefaults.DragHandle(color = Color.Gray) },
            containerColor = Color.Transparent,
            sheetContent = {
                CompositionLocalProvider(LocalViewConfiguration provides quick) {
                    LazyVerticalGrid(
                        GridCells.Adaptive(72.dp),
                        Modifier.fillMaxSize().semantics { contentDescription = "STICKER DRAWER" },
                        contentPadding = PaddingValues(8.dp, 0.dp, 8.dp, 8.dp + WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()),
                    ) {
                        items(stickers, key = { it.id }) { StickerCell(it, lift, onPick, onClose) }
                    }
                }
            },
        ) {
            Box(
                Modifier.fillMaxSize().clickable(remember { MutableInteractionSource() }, indication = null, onClickLabel = "CLOSE STICKERS") { close() },
            )
        }
    }
}

@Composable
private fun StickerCell(sticker: Sticker, lift: StickerLift, onPick: (Sticker) -> Unit, onPlaced: () -> Unit) {
    val image by produceState<ImageBitmap?>(null, sticker) { value = withContext(Dispatchers.IO) { StickerImages.of(sticker) } }
    val haptics = LocalHapticFeedback.current
    val pick by rememberUpdatedState(onPick)
    val placed by rememberUpdatedState(onPlaced)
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
                    onDragEnd = { if (lift.drop()) placed() },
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
