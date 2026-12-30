package com.artifact.facsimile

import androidx.compose.animation.core.AnimationState
import androidx.compose.animation.core.animateDecay
import androidx.compose.animation.splineBasedDecay
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateRotation
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.isSpecified
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEvent
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.input.pointer.changedToDownIgnoreConsumed
import androidx.compose.ui.input.pointer.isPrimaryPressed
import androidx.compose.ui.input.pointer.isSecondaryPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlin.math.ceil
import kotlin.math.roundToInt
import android.graphics.Bitmap as AndroidBitmap
import androidx.compose.ui.graphics.drawscope.Stroke as Line

/** Where one page of the FAX view has its paper, so a touch on the page is a place on the sheet. */
class SheetFrame {
    var page: LayoutCoordinates? = null
    var paper: LayoutCoordinates? = null
    /** REMOVE, on the sticker selected. */
    var remove: LayoutCoordinates? = null

    /** The paper's width in pixels; 0 when it is not on screen. */
    val width: Float get() = paper?.takeIf { it.isAttached }?.size?.width?.toFloat() ?: 0f

    /** A place on the page as one on the sheet, in sheet widths. */
    fun at(position: Offset): Offset? {
        val page = page?.takeIf { it.isAttached } ?: return null
        val paper = paper?.takeIf { it.isAttached } ?: return null
        if (paper.size.width == 0) return null
        return paper.localPositionOf(page, position) / paper.size.width.toFloat()
    }

    fun isRemove(position: Offset): Boolean {
        val page = page?.takeIf { it.isAttached } ?: return false
        val remove = remove?.takeIf { it.isAttached } ?: return false
        return page.localBoundingBoxOf(remove).contains(position)
    }

    /** The middle of the paper showing, in sheet widths down. */
    val middle: Float
        get() {
            val height = page?.takeIf { it.isAttached }?.size?.height ?: return 0f
            val top = at(Offset.Zero)?.y ?: return 0f
            val bottom = at(Offset(0f, height.toFloat()))?.y ?: return 0f
            val end = paper?.let { it.size.height / width } ?: return 0f
            return (maxOf(0f, top) + minOf(end, bottom)) / 2
        }
}

/** Makes the sheet at least as long as its marks, as the renderer does. The stroke under the pen counts. */
fun Modifier.atLeastMarks(board: MarksBoard): Modifier = layout { measurable, constraints ->
    val sheet = measurable.measure(constraints)
    val height = maxOf(sheet.height, ceil(board.bottom * sheet.width).toInt())
    layout(sheet.width, height) { sheet.place(0, 0) }
}

/**
 * The touches of a page that draw, erase and move stickers. It sees each before the fields under it
 * and the scroll and the pager around it, and consumes those it takes, so a stylus never scrolls,
 * pages or writes into a field. Every other touch goes on as it was.
 */
fun Modifier.marksInput(board: MarksBoard, frame: SheetFrame, scroll: ScrollState, enabled: Boolean, canMark: Boolean): Modifier = composed {
    val scope = rememberCoroutineScope()
    val isEnabled by rememberUpdatedState(enabled)
    val marks by rememberUpdatedState(canMark)
    pointerInput(board, frame, scroll) {
        val touch = MarksTouch(board, frame, scroll, scope, this, viewConfiguration.touchSlop)
        awaitPointerEventScope {
            try {
                while (true) touch.on(awaitPointerEvent(PointerEventPass.Initial), isEnabled, marks)
            } finally {
                touch.stop()
            }
        }
    }
}

private class MarksTouch(
    private val board: MarksBoard,
    private val frame: SheetFrame,
    private val scroll: ScrollState,
    private val scope: CoroutineScope,
    private val density: Density,
    private val slop: Float,
) {
    private sealed interface Mode {
        data object None : Mode
        /** Touches nothing here takes; two of them may still take the sticker selected. */
        class Watch(val from: Offset, var moved: Boolean = false) : Mode
        /** A pen's line, or an eraser's; [last] is where it was. */
        class Line(val id: PointerId, var erasing: Boolean, var last: Offset? = null) : Mode
        /** Two fingers with DRAW on. */
        class Scroll(val speed: VelocityTracker = VelocityTracker(), var y: Float = 0f) : Mode
        class Sticker(val key: Int, val from: Offset, var moving: Boolean = false) : Mode
    }

    private var mode: Mode = Mode.None
    /** Touches on REMOVE, which takes them itself. */
    private val passed = HashSet<PointerId>()
    /** A palm: touches down with a stylus, taken for nothing until they lift. */
    private val palms = HashSet<PointerId>()

    private val PointerInputChange.isStylus get() = type == PointerType.Stylus || type == PointerType.Eraser
    private val PointerInputChange.isTouching get() = pressed || previousPressed

    fun on(event: PointerEvent, enabled: Boolean, canMark: Boolean) {
        for (c in event.changes) if (c.changedToDownIgnoreConsumed() && frame.isRemove(c.position)) passed += c.id
        val stylus = event.changes.firstOrNull { it.isStylus && it.isTouching && it.id !in passed }
        if (stylus != null) {
            for (c in event.changes) if (!c.isStylus) {
                if (c.isTouching) palms += c.id
                c.consume()
            }
            if (enabled && canMark) {
                // A stylus's own buttons are the primary and the secondary; its tip alone is none.
                line(stylus, stylus.type == PointerType.Eraser || event.buttons.isPrimaryPressed || event.buttons.isSecondaryPressed || erases)
            } else {
                stop()
                stylus.consume()
            }
        } else if (enabled) {
            fingers(event, canMark)
        } else {
            stop()
        }
        for (c in event.changes) if (!c.pressed) {
            passed -= c.id
            palms -= c.id
        }
    }

    fun stop() {
        if (mode !is Mode.None) board.cancel()
        mode = Mode.None
    }

    private val erases: Boolean get() = board.drawing && board.tool == MarksBoard.Tool.ERASER

    // MARK: Drawing

    private fun line(c: PointerInputChange, erasing: Boolean) {
        var line = mode as? Mode.Line
        if (line == null || line.id != c.id) {
            // The palm got here first, or a stylus lifted unseen.
            stop()
            board.select(null)
            board.begin()
            line = Mode.Line(c.id, erasing)
            mode = line
        } else if (line.erasing != erasing && c.pressed) {
            // The stylus's button, pressed or let go on the way.
            board.commit()
            board.begin()
            line.erasing = erasing
        }
        for (h in c.historical) to(line, h.position)
        to(line, c.position)
        if (c.pressed) {
            board.showPen()
        } else {
            // A lift already consumed is a touch the system took back.
            if (c.isConsumed) board.cancel() else board.commit()
            mode = Mode.None
        }
        c.consume()
    }

    private fun to(line: Mode.Line, position: Offset) {
        val at = frame.at(position) ?: return
        if (line.erasing) {
            val last = line.last ?: at
            board.erase(last.x, last.y, at.x, at.y)
        } else {
            board.pen(at.x, at.y)
        }
        line.last = at
    }

    // MARK: Fingers

    private fun fingers(event: PointerEvent, canMark: Boolean) {
        for (c in event.changes) if (c.id in palms) c.consume()
        val touching = event.changes.filter { it.isTouching && it.id !in palms && it.id !in passed }
        if (touching.isEmpty()) return
        val down = touching.filter { it.pressed }
        if (board.drawing && canMark) draw(event, touching, down) else stickers(event, touching, down)
        if (down.isEmpty()) mode = Mode.None
    }

    /** DRAW is on: one finger draws, two scroll. */
    private fun draw(event: PointerEvent, touching: List<PointerInputChange>, down: List<PointerInputChange>) {
        val now = mode
        when {
            now is Mode.Scroll -> {
                val dy = event.calculatePan().y
                now.y += dy
                now.speed.addPosition(touching[0].uptimeMillis, Offset(0f, now.y))
                scroll.dispatchRawDelta(-dy)
                if (down.isEmpty()) fling(-now.speed.calculateVelocity().y)
            }
            down.size > 1 -> {
                // The first finger's line was the start of a scroll.
                stop()
                mode = Mode.Scroll()
            }
            now is Mode.Line -> touching.firstOrNull { it.id == now.id }?.let { line(it, erases) }
            touching[0].changedToDownIgnoreConsumed() -> line(touching[0], erases)
        }
        for (c in touching) c.consume()
    }

    private fun fling(speed: Float) {
        scope.launch {
            scroll.scroll {
                var last = 0f
                AnimationState(0f, speed).animateDecay(splineBasedDecay(density)) {
                    val moved = scrollBy(value - last)
                    if (kotlin.math.abs(value - last - moved) > 0.5f) cancelAnimation()
                    last = value
                }
            }
        }
    }

    /** One finger moves a sticker, two scale and turn it, a tap selects it. A finger beside them scrolls, pages and taps. */
    private fun stickers(event: PointerEvent, touching: List<PointerInputChange>, down: List<PointerInputChange>) {
        if (mode is Mode.None) {
            val first = touching[0]
            if (!first.changedToDownIgnoreConsumed()) return
            val at = frame.at(first.position) ?: return
            val hit = board.marks.stickerAt(at.x, at.y, least = with(density) { 40.dp.toPx() } / frame.width)
            mode = if (hit != null) Mode.Sticker(hit.key, first.position) else Mode.Watch(first.position)
        }
        (mode as? Mode.Watch)?.let { watch ->
            val key = board.selected
            if (down.size > 1 && key != null) {
                mode = Mode.Sticker(key, down[0].position)
            } else {
                if (touching.any { (it.position - watch.from).getDistance() > slop }) watch.moved = true
                // A tap beside the sticker lets it go.
                if (down.isEmpty() && !watch.moved) board.select(null)
                return
            }
        }
        val now = mode as? Mode.Sticker ?: return
        if (!now.moving && (down.size > 1 || touching.any { (it.position - now.from).getDistance() > slop })) {
            now.moving = true
            board.begin()
            board.raise(now.key)
            board.select(now.key)
        }
        if (now.moving) {
            val pan = event.calculatePan() / frame.width
            val zoom = event.calculateZoom()
            val turn = event.calculateRotation()
            val about = event.calculateCentroid(useCurrent = false).takeIf { it.isSpecified }?.let { frame.at(it) }
            board.change(now.key) {
                if (about == null) it.moved(pan.x, pan.y) else it.moved(pan.x, pan.y, zoom, turn, about.x, about.y)
            }
        }
        if (down.isEmpty()) {
            when {
                touching.any { it.isConsumed } -> board.cancel()
                now.moving -> board.commit()
                else -> {
                    board.raise(now.key)
                    board.select(now.key)
                }
            }
        }
        for (c in touching) c.consume()
    }
}

/**
 * The marks over the paper, as they print: the strokes, the stroke under the pen, then the stickers,
 * and REMOVE by the one selected. To TalkBack each sticker is an element, with actions for what
 * fingers do.
 */
@Composable
fun SheetMarks(board: MarksBoard, frame: SheetFrame, enabled: Boolean, modifier: Modifier = Modifier) {
    Box(modifier) {
        val paths = remember { HashMap<Stroke, Path>() }
        // A layer of its own, so the stroke under the pen does not draw the others again.
        Canvas(Modifier.matchParentSize().graphicsLayer { clip = true }) {
            val strokes = board.marks.strokes
            if (paths.size > 2 * strokes.size + 16) paths.keys.retainAll(strokes.toSet())
            for (s in strokes) line(paths.getOrPut(s) { path(s) })
        }
        Canvas(Modifier.matchParentSize().graphicsLayer { clip = true }) { board.live?.let { line(path(it)) } }
        val marks = board.marks
        if (marks.strokes.isNotEmpty()) Box(Modifier.size(1.dp).semantics { contentDescription = "DRAWING" })
        Canvas(Modifier.matchParentSize().clipToBounds()) { for (s in marks.stickers) sticker(s) }
        for (s in marks.stickers) key(s.key) { StickerNode(board, s, enabled) }
        marks.stickers.firstOrNull { it.key == board.selected }?.takeIf { enabled }?.let { s ->
            Canvas(Modifier.matchParentSize()) { outline(s) }
            RemoveButton(s, Modifier.onPlaced { frame.remove = it }) { board.remove(s.key) }
        }
    }
}

/** A stroke's curve, in sheet widths. */
private fun path(s: Stroke): Path = Path().apply {
    moveTo(s.x(0), s.y(0))
    // A dot is a line of no length with round ends.
    if (s.count == 1) lineTo(s.x(0), s.y(0))
    s.curve(to = { x, y -> lineTo(x, y) }, quad = { cx, cy, x, y -> quadraticTo(cx, cy, x, y) })
}

private fun DrawScope.line(path: Path) {
    val w = size.width
    drawContext.canvas.save()
    drawContext.canvas.scale(w, w)
    drawPath(path, Color.Black, style = Line(Pen.WIDTH, cap = StrokeCap.Round, join = StrokeJoin.Round))
    drawContext.canvas.restore()
}

/** The picture's dots, sharp at any size, where they print. */
private fun DrawScope.sticker(s: PlacedSticker) {
    val w = size.width
    val middle = Offset(s.x * w, s.y * w)
    val dst = IntSize((s.width * w).roundToInt().coerceAtLeast(1), (s.height * w).roundToInt().coerceAtLeast(1))
    rotate(s.turn, middle) {
        drawImage(
            StickerImages.of(s.sticker),
            dstOffset = IntOffset((middle.x - dst.width / 2f).roundToInt(), (middle.y - dst.height / 2f).roundToInt()),
            dstSize = dst,
            filterQuality = FilterQuality.None,
        )
    }
}

private fun DrawScope.outline(s: PlacedSticker) {
    val w = size.width
    val middle = Offset(s.x * w, s.y * w)
    val pad = 4.dp.toPx()
    val box = Size(s.width * w + 2 * pad, s.height * w + 2 * pad)
    val from = Offset(middle.x - box.width / 2, middle.y - box.height / 2)
    val dash = 5.dp.toPx()
    rotate(s.turn, middle) {
        drawRect(Color.White, from, box, style = Line(1.5.dp.toPx()))
        drawRect(Color.Black, from, box, style = Line(1.5.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(dash, dash))))
    }
}

/** The stickers' pictures as bitmaps, made once each. */
private object StickerImages {
    private val images = HashMap<String, ImageBitmap>()

    fun of(sticker: Sticker): ImageBitmap = images.getOrPut(sticker.id) {
        val art = sticker.art
        val argb = IntArray(art.dots.size) {
            when (art.dots[it]) {
                StickerArt.BLACK -> 0xFF000000.toInt()
                StickerArt.WHITE -> 0xFFFFFFFF.toInt()
                else -> 0
            }
        }
        AndroidBitmap.createBitmap(argb, art.width, art.height, AndroidBitmap.Config.ARGB_8888).asImageBitmap()
    }
}

/** What TalkBack reads and does on a sticker. Fingers are [MarksTouch]'s. */
@Composable
private fun StickerNode(board: MarksBoard, s: PlacedSticker, enabled: Boolean) {
    val isSelected = board.selected == s.key
    fun change(label: String, how: (PlacedSticker) -> PlacedSticker) = CustomAccessibilityAction(label) {
        board.begin()
        board.change(s.key, how)
        board.commit()
        true
    }
    Box(
        Modifier
            .layout { measurable, constraints ->
                val w = constraints.maxWidth
                val box = androidx.compose.ui.unit.Constraints.fixed((2 * s.reachX * w).roundToInt(), (2 * s.reachY * w).roundToInt())
                val node = measurable.measure(box)
                layout(0, 0) { node.place(((s.x - s.reachX) * w).roundToInt(), (s.top * w).roundToInt()) }
            }
            .semantics {
                contentDescription = "STICKER ${s.sticker.name}"
                selected = isSelected
                if (enabled) {
                    onClick("SELECT") {
                        board.select(s.key)
                        true
                    }
                    customActions = listOf(
                        CustomAccessibilityAction("REMOVE") {
                            board.remove(s.key)
                            true
                        },
                        change("MOVE UP") { it.moved(0f, -A11Y_STEP) },
                        change("MOVE DOWN") { it.moved(0f, A11Y_STEP) },
                        change("MOVE LEFT") { it.moved(-A11Y_STEP, 0f) },
                        change("MOVE RIGHT") { it.moved(A11Y_STEP, 0f) },
                        change("LARGER") { it.moved(0f, 0f, scale = 1.25f) },
                        change("SMALLER") { it.moved(0f, 0f, scale = 0.8f) },
                        change("TURN") { it.moved(0f, 0f, turned = 15f) },
                    )
                }
            },
    )
}

/** How far TalkBack's MOVE goes, in sheet widths. */
private const val A11Y_STEP = 0.1f

/** REMOVE over the sticker selected, or under it with no room over it. */
@Composable
private fun RemoveButton(s: PlacedSticker, modifier: Modifier, onClick: () -> Unit) {
    Box(
        Modifier
            .layout { measurable, constraints ->
                val w = constraints.maxWidth
                val node = measurable.measure(constraints.copy(minWidth = 0, minHeight = 0))
                val x = (s.x * w - node.width / 2f).roundToInt().coerceIn(0, maxOf(0, w - node.width))
                val over = (s.top * w).roundToInt() - node.height
                layout(0, 0) { node.place(x, if (over >= 0) over else (s.bottom * w).roundToInt()) }
            }
            .then(modifier)
            .clickable(role = Role.Button, onClick = onClick)
            .semantics { contentDescription = "REMOVE STICKER ${s.sticker.name}" }
            .heightIn(min = 48.dp)
            .padding(horizontal = 8.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            "REMOVE",
            color = Color.White,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            style = MaterialTheme.typography.labelMedium,
            // The white edge shows it on black ink.
            modifier = Modifier.background(Color.Black).border(1.5.dp, Color.White).padding(horizontal = 10.dp, vertical = 6.dp),
        )
    }
}

/** The sticker sheet: every sticker with its name. A tap puts it on. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun StickerSheet(stickers: List<Sticker>, onPick: (Sticker) -> Unit, onDismiss: () -> Unit) {
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = MaterialTheme.colorScheme.background) {
        Text("STICKERS", fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 16.dp))
        LazyVerticalGrid(GridCells.Adaptive(112.dp), Modifier.fillMaxWidth(), contentPadding = PaddingValues(12.dp)) {
            items(stickers, key = { it.id }) { sticker ->
                Column(
                    Modifier.clickable(role = Role.Button) { onPick(sticker) }.padding(12.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Canvas(Modifier.size(72.dp)) {
                        val art = sticker.art
                        val scale = minOf(size.width / art.width, size.height / art.height)
                        val dst = IntSize((art.width * scale).roundToInt(), (art.height * scale).roundToInt())
                        drawImage(
                            StickerImages.of(sticker),
                            dstOffset = IntOffset(((size.width - dst.width) / 2).roundToInt(), ((size.height - dst.height) / 2).roundToInt()),
                            dstSize = dst,
                            filterQuality = FilterQuality.None,
                        )
                    }
                    Text(sticker.name, style = MaterialTheme.typography.labelMedium)
                }
            }
        }
    }
}
