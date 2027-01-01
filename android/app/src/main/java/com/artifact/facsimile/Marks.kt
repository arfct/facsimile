package com.artifact.facsimile

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * What is drawn and stuck on a fax (docs/plans/2026-12-30-draw-and-stickers.md). Everything is in
 * sheet widths from the sheet's top left corner, so a mark stays where it is when the form, the
 * paper's size or SD and HD change. Pure Kotlin, so it is tested on the JVM.
 *
 * A nib is what draws a stroke: a pen, or whiteout.
 */
enum class Nib(
    /** Units of the 192-unit sheet, each 2 dots at SD and 3 at HD. */
    val units: Int,
    /** Covers what is under it, the form and the text too, and prints as bare paper. */
    val isWhite: Boolean = false,
    /** How far each row of dots of 576 goes either side of the middle, in [MarksLayer] pixels. */
    rows: IntArray,
) {
    THIN(1, rows = intArrayOf(1, 2, 3, 3, 2, 1)),
    THICK(2, rows = dotRows(2, 3, 3, 3, 3, 2)),
    WHITEOUT(4, isWhite = true, rows = dotRows(2, 4, 5, 5, 6, 6, 6, 6, 5, 5, 4, 2));

    /** A [MarksLayer] row each. */
    internal val rows: IntArray = rows

    /** A tap: the thinnest is square, one whole unit. */
    internal val tap: IntArray = if (units == 1) IntArray(6) { 3 } else rows

    /** In sheet widths. */
    val width: Float get() = units / 192f

    /** How far from a line there can be ink: half the nib, and a layer pixel for its middle being put on the dots. */
    val reach: Float get() = width / 2 + 1.1f / 1152

    /** The same for a tap, which is put on the units of the sheet. */
    val tapReach: Float get() = width / 2 + 3.1f / 1152

    /**
     * Where the nib's middle goes for a place in layer pixels, so that its sides are on the sides of
     * dots of 576, and a tap's on those of the units of the 192-unit sheet, whole dots at SD and HD.
     */
    internal fun snap(at: Float, tap: Boolean = false): Int {
        val grid = if (tap) 6 else 2
        // Off by a little: a level line where two places meet would go to both.
        val to = (at + 0.01f) / grid
        return if (units % 2 == 1) floor(to).toInt() * grid + grid / 2 else floor(to + 0.5f).toInt() * grid
    }
}

/** Rows of whole dots of 576, each two pixels of the layer. */
private fun dotRows(vararg half: Int) = IntArray(half.size * 2) { half[it / 2] * 2 }

/** How far from the eraser's middle a line is still touched. */
internal const val ERASER_REACH = 5f / 384

/** One stroke of the pen or of whiteout: [points] are x, y, x, y in sheet widths. One point is a dot. */
class Stroke(val points: FloatArray, val nib: Nib = Nib.THIN) {
    init {
        require(points.size >= 2 && points.size % 2 == 0) { "points are pairs" }
    }

    val count: Int get() = points.size / 2
    fun x(i: Int): Float = points[2 * i]
    fun y(i: Int): Float = points[2 * i + 1]

    /**
     * The line as it is drawn and printed: a curve through the middles of the points, cut into
     * short straight pieces, x, y, x, y.
     */
    val line: FloatArray by lazy {
        if (count < 3) return@lazy points
        val out = ArrayList<Float>(points.size * 3)
        fun add(x: Float, y: Float) {
            out += x
            out += y
        }
        add(x(0), y(0))
        curve(
            to = ::add,
            quad = { cx, cy, x, y ->
                val x0 = out[out.size - 2]
                val y0 = out[out.size - 1]
                val steps = ceil((hypot(cx - x0, cy - y0) + hypot(x - cx, y - cy)) / STEP).toInt().coerceIn(1, 24)
                for (k in 1..steps) {
                    val t = k.toFloat() / steps
                    val u = 1 - t
                    add(u * u * x0 + 2 * u * t * cx + t * t * x, u * u * y0 + 2 * u * t * cy + t * t * y)
                }
            },
        )
        out.toFloatArray()
    }

    /** The curve after the first point: straight to the first middle, a quadratic to each next one, straight to the end. */
    fun curve(to: (Float, Float) -> Unit, quad: (Float, Float, Float, Float) -> Unit) {
        if (count == 1) return
        if (count > 2) to((x(0) + x(1)) / 2, (y(0) + y(1)) / 2)
        for (i in 1 until count - 1) quad(x(i), y(i), (x(i) + x(i + 1)) / 2, (y(i) + y(i + 1)) / 2)
        to(x(count - 1), y(count - 1))
    }

    /** How far from its points there can be ink. */
    private val reach: Float get() = if (count == 1) nib.tapReach else nib.reach

    val left: Float by lazy { edge(0) { a, b -> min(a, b) } - reach }
    val right: Float by lazy { edge(0) { a, b -> max(a, b) } + reach }
    val top: Float by lazy { edge(1) { a, b -> min(a, b) } - reach }
    val bottom: Float by lazy { edge(1) { a, b -> max(a, b) } + reach }

    private inline fun edge(axis: Int, pick: (Float, Float) -> Float): Float {
        var e = line[axis]
        for (i in axis until line.size step 2) e = pick(e, line[i])
        return e
    }

    /** Whether any of it is on the paper, which has no end downwards but the longest a layer may be. */
    val isOnPaper: Boolean get() = right > 0 && left < 1 && bottom > 0 && top < Marks.MAX_LENGTH

    /** Whether the eraser, moved from one point to the other, touches it. */
    fun touches(ax: Float, ay: Float, bx: Float, by: Float, reach: Float = ERASER_REACH + nib.width / 2): Boolean {
        if (max(ax, bx) + reach < left || min(ax, bx) - reach > right || max(ay, by) + reach < top || min(ay, by) - reach > bottom) return false
        if (line.size == 2) return Geometry.distance(line[0], line[1], ax, ay, bx, by) <= reach
        for (i in 0 until line.size / 2 - 1) {
            if (Geometry.distance(line[2 * i], line[2 * i + 1], line[2 * i + 2], line[2 * i + 3], ax, ay, bx, by) <= reach) return true
        }
        return false
    }

    private companion object {
        /** The longest straight piece of a curve. */
        const val STEP = 1.5f / 384
    }
}

private object Geometry {
    /** From a point to a line's nearest point. */
    fun distance(px: Float, py: Float, ax: Float, ay: Float, bx: Float, by: Float): Float {
        val dx = bx - ax
        val dy = by - ay
        val l = dx * dx + dy * dy
        val t = if (l == 0f) 0f else (((px - ax) * dx + (py - ay) * dy) / l).coerceIn(0f, 1f)
        return hypot(px - (ax + t * dx), py - (ay + t * dy))
    }

    /** Between two lines; 0 where they cross. */
    fun distance(ax: Float, ay: Float, bx: Float, by: Float, cx: Float, cy: Float, dx: Float, dy: Float): Float {
        fun side(px: Float, py: Float, qx: Float, qy: Float, rx: Float, ry: Float) = (qx - px) * (ry - py) - (qy - py) * (rx - px)
        val a = side(ax, ay, bx, by, cx, cy)
        val b = side(ax, ay, bx, by, dx, dy)
        val c = side(cx, cy, dx, dy, ax, ay)
        val d = side(cx, cy, dx, dy, bx, by)
        if (a * b < 0 && c * d < 0) return 0f
        return minOf(
            distance(ax, ay, cx, cy, dx, dy), distance(bx, by, cx, cy, dx, dy),
            distance(cx, cy, ax, ay, bx, by), distance(dx, dy, ax, ay, bx, by),
        )
    }
}

/** A sticker's picture, a byte a dot: [CLEAR], [BLACK] or [WHITE]. */
class StickerArt(val width: Int, val height: Int, val dots: ByteArray) {
    init {
        require(width > 0 && height > 0 && dots.size == width * height)
    }

    companion object {
        const val CLEAR: Byte = 0
        const val BLACK: Byte = 1
        const val WHITE: Byte = 2
        const val DARK: Byte = 3
        const val LIGHT: Byte = 4

        /** The four grays, by dot: nothing, black, white, dark and light gray. */
        val GRAYS = intArrayOf(255, 0, 255, 85, 170)

        /** From ARGB pixels: under half covered is clear, the rest the nearest of the four grays. */
        fun of(argb: IntArray, width: Int, height: Int) = StickerArt(width, height, ByteArray(width * height) { i ->
            val p = argb[i]
            val gray = Threshold.grey(p or (0xFF shl 24))
            when {
                p ushr 24 < 128 -> CLEAR
                gray < 43 -> BLACK
                gray < 128 -> DARK
                gray < 213 -> LIGHT
                else -> WHITE
            }
        })

        /** [of] with each block of pixels that are all one made one dot: a pack for Messages has its pixel art blown up. */
        fun reduced(argb: IntArray, width: Int, height: Int): StickerArt {
            tailrec fun divisor(a: Int, b: Int): Int = if (b == 0) a else divisor(b, a % b)
            // The pixels change only at multiples of the block's side.
            var side = divisor(width, height)
            for (y in 0 until height) {
                if (side == 1) break
                val row = y * width
                if (y > 0) {
                    if ((0 until width).all { argb[row + it] == argb[row - width + it] }) continue
                    side = divisor(side, y)
                }
                for (x in 1 until width) if (argb[row + x] != argb[row + x - 1]) side = divisor(side, x)
            }
            val w = width / side
            return of(IntArray(w * (height / side)) { argb[it / w * side * width + it % w * side] }, w, height / side)
        }
    }
}

/** A sticker in the drawer. [width] is how wide it is put on, in sheet widths, and [ratio] its height over its width. */
class Sticker(val id: String, val name: String, val width: Float, val ratio: Float, read: () -> StickerArt) {
    constructor(id: String, name: String, width: Float, art: StickerArt) : this(id, name, width, art.height.toFloat() / art.width, { art })

    /** Read the first time, which takes some milliseconds. */
    val art: StickerArt by lazy(read)
}

/** A sticker on the sheet: its middle, its width and its turn clockwise in degrees. [key] tells it from another of the same. */
data class PlacedSticker(val key: Int, val sticker: Sticker, val x: Float, val y: Float, val width: Float, val turn: Float = 0f) {
    val height: Float get() = width * sticker.ratio

    private val cos: Float get() = cos(turn * PI / 180).toFloat()
    private val sin: Float get() = sin(turn * PI / 180).toFloat()

    /** Half of the upright box around it, turned as it is. */
    val reachX: Float get() = (abs(width * cos) + abs(height * sin)) / 2
    val reachY: Float get() = (abs(width * sin) + abs(height * cos)) / 2
    val top: Float get() = y - reachY
    val bottom: Float get() = y + reachY

    /** A place on the sheet, on the sticker's own axes from its middle. */
    fun local(px: Float, py: Float): Pair<Float, Float> {
        val dx = px - x
        val dy = py - y
        return (dx * cos + dy * sin) to (dy * cos - dx * sin)
    }

    /** Whether a finger at a place is on it; a small one is as big as [least] to a finger. */
    fun contains(px: Float, py: Float, least: Float = 0f): Boolean {
        val (u, v) = local(px, py)
        return abs(u) <= max(width, least) / 2 && abs(v) <= max(height, least) / 2
    }

    /** Moved by [dx], [dy], and scaled and turned about [cx], [cy], where the fingers were. Its middle stays on the paper. */
    fun moved(dx: Float, dy: Float, scale: Float = 1f, turned: Float = 0f, cx: Float = x, cy: Float = y): PlacedSticker {
        val w = (width * scale).coerceIn(MIN_WIDTH, MAX_WIDTH)
        val s = w / width
        val c = cos(turned * PI / 180).toFloat()
        val n = sin(turned * PI / 180).toFloat()
        val ox = (x - cx) * s
        val oy = (y - cy) * s
        return copy(
            x = (cx + ox * c - oy * n + dx).coerceIn(0f, 1f),
            y = (cy + ox * n + oy * c + dy).coerceIn(0f, Marks.MAX_LENGTH - MAX_WIDTH),
            width = w,
            turn = (turn + turned) % 360,
        )
    }

    companion object {
        const val MIN_WIDTH = 0.04f
        const val MAX_WIDTH = 1.5f
    }
}

/** The strokes, oldest first, each over those before it, and the stickers over them, the last one touched on top. */
data class Marks(val strokes: List<Stroke> = emptyList(), val stickers: List<PlacedSticker> = emptyList()) {
    val isEmpty: Boolean get() = strokes.isEmpty() && stickers.isEmpty()

    /** Where the last mark ends, in sheet widths down; 0 with none. */
    val bottom: Float get() = min(MAX_LENGTH, max(strokes.maxOfOrNull { it.bottom } ?: 0f, stickers.maxOfOrNull { it.bottom } ?: 0f))

    fun drawing(stroke: Stroke): Marks = if (stroke.isOnPaper) copy(strokes = strokes + stroke) else this

    /** Without the strokes the eraser touches from one point to the other. Stickers stay. */
    fun erasing(ax: Float, ay: Float, bx: Float, by: Float): Marks {
        val left = strokes.filterNot { it.touches(ax, ay, bx, by) }
        return if (left.size == strokes.size) this else copy(strokes = left)
    }

    /** The sticker on top at a place. */
    fun stickerAt(x: Float, y: Float, least: Float = 0f): PlacedSticker? = stickers.lastOrNull { it.contains(x, y, least) }

    fun placing(sticker: PlacedSticker): Marks = copy(stickers = stickers + sticker)
    fun changing(sticker: PlacedSticker): Marks = copy(stickers = stickers.map { if (it.key == sticker.key) sticker else it })
    fun raising(key: Int): Marks {
        val raised = stickers.firstOrNull { it.key == key } ?: return this
        return if (stickers.last().key == key) this else copy(stickers = stickers - raised + raised)
    }
    fun removing(key: Int): Marks = copy(stickers = stickers.filterNot { it.key == key })

    companion object {
        /** The most widths down a layer goes. */
        const val MAX_LENGTH = 20f
    }
}

/**
 * The marks of one FAX view, with what UNDO goes back to, the stroke being drawn and the sticker
 * selected. A change made with a finger or a stylus is between [begin] and [commit], or [cancel];
 * it is one step to UNDO, however many strokes the eraser took.
 */
class MarksBoard {
    enum class Tool(val nib: Nib) {
        THIN(Nib.THIN), THICK(Nib.THICK), WHITEOUT(Nib.WHITEOUT);

        val isPen: Boolean get() = !nib.isWhite
    }

    var marks by mutableStateOf(Marks())
        private set

    /** The stroke under the pen, not yet one of the [marks]. */
    var live by mutableStateOf<Stroke?>(null)
        private set

    /** The sticker with REMOVE on it, by its key. */
    var selected by mutableStateOf<Int?>(null)
        private set

    /** DRAW is on: a finger draws, and [tool] is what a finger and a stylus do. */
    var drawing by mutableStateOf(false)
        private set
    var tool by mutableStateOf(Tool.THIN)
        private set

    /** The pen last chosen, which DRAW opens on and a stylus draws with. */
    private var lastPen = Tool.THIN

    private var past by mutableStateOf(emptyList<Marks>())
    private var before: Marks? = null
    private var pen = FloatArray(0)
    private var penSize = 0
    /** Of the stroke being drawn: a tool chosen on the way is for the next. */
    private var nib = Nib.THIN
    private var penBottom = 0f
    private var keys = 0

    val canUndo: Boolean get() = past.isNotEmpty()

    /** What UNDO would leave. */
    val previous: Marks? get() = past.lastOrNull()

    /** Where the last mark ends, the stroke being drawn too. */
    val bottom: Float get() = if (live == null) marks.bottom else max(marks.bottom, min(Marks.MAX_LENGTH, penBottom))

    fun draw(on: Boolean) {
        drawing = on
        tool = lastPen
        selected = null
    }

    fun choose(tool: Tool) {
        this.tool = tool
        if (tool.isPen) lastPen = tool
    }

    fun begin() {
        before = marks
        nib = tool.nib
    }

    fun commit() {
        if (penSize > 0) marks = marks.drawing(Stroke(pen.copyOf(penSize), nib))
        endStroke()
        before?.let { if (it != marks) past = (past + it).takeLast(MAX_STEPS) }
        before = null
    }

    fun cancel() {
        endStroke()
        before?.let { marks = it }
        before = null
    }

    private fun endStroke() {
        penSize = 0
        penBottom = 0f
        live = null
    }

    /** The pen comes to a place. One nearer than half a dot to the last is left out. */
    fun pen(x: Float, y: Float) {
        if (penSize >= 2 && hypot(x - pen[penSize - 2], y - pen[penSize - 1]) < 0.5f / 384) return
        if (penSize + 2 > pen.size) pen = pen.copyOf(max(256, pen.size * 2))
        pen[penSize++] = x
        pen[penSize++] = y
        if (x in 0f..1f) penBottom = max(penBottom, y + nib.reach)
    }

    /** Shows what the pen has drawn so far. */
    fun showPen() {
        if (penSize > 0) live = Stroke(pen.copyOf(penSize), nib)
    }

    fun erase(ax: Float, ay: Float, bx: Float, by: Float) {
        marks = marks.erasing(ax, ay, bx, by)
    }

    fun select(key: Int?) {
        selected = key
    }

    fun raise(key: Int) {
        marks = marks.raising(key)
    }

    /** Changes a sticker, between [begin] and [commit]. */
    fun change(key: Int, change: (PlacedSticker) -> PlacedSticker) {
        marks.stickers.firstOrNull { it.key == key }?.let { marks = marks.changing(change(it)) }
    }

    /** Puts [sticker] on with its middle at [y] widths down, whole on the paper, and beside one put there before. */
    fun place(sticker: Sticker, y: Float) {
        begin()
        val new = PlacedSticker(++keys, sticker, 0.5f, 0f, sticker.width)
        var at = new.copy(y = max(y, new.reachY).coerceAtMost(Marks.MAX_LENGTH - PlacedSticker.MAX_WIDTH))
        while (marks.stickers.any { hypot(it.x - at.x, it.y - at.y) < NUDGE / 2 } && at.x < 0.9f) at = at.copy(x = at.x + NUDGE, y = at.y + NUDGE)
        marks = marks.placing(at)
        commit()
        selected = at.key
    }

    /** Puts [sticker] on with its middle where it was let go. */
    fun drop(sticker: Sticker, x: Float, y: Float) {
        begin()
        val new = PlacedSticker(++keys, sticker, x, y, sticker.width).moved(0f, 0f)
        marks = marks.placing(new)
        commit()
        selected = new.key
    }

    fun remove(key: Int) {
        begin()
        marks = marks.removing(key)
        commit()
        if (selected == key) selected = null
    }

    fun undo() {
        val last = past.lastOrNull() ?: return
        cancel()
        past = past.dropLast(1)
        marks = last
        if (last.stickers.none { it.key == selected }) selected = null
    }

    private companion object {
        const val MAX_STEPS = 200
        const val NUDGE = 0.04f
    }
}
