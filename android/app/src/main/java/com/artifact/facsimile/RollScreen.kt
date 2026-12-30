package com.artifact.facsimile

import android.graphics.Bitmap
import android.provider.Settings
import android.view.HapticFeedbackConstants
import androidx.compose.animation.core.AnimationState
import androidx.compose.animation.core.DecayAnimationSpec
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateDecay
import androidx.compose.animation.core.animateTo
import androidx.compose.animation.core.calculateTargetValue
import androidx.compose.animation.core.spring
import androidx.compose.animation.rememberSplineBasedDecay
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.FlingBehavior
import androidx.compose.foundation.gestures.ScrollScope
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.positionInParent
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Settings
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * The roll: one strip of receipt paper on a plain ground, coming out of a
 * printer's slot at the bottom of the screen. The newest fax is nearest the
 * slot. There is nothing else in the feed.
 */
object Roll {
    /** The paper is 58 mm with 48 mm printed: 384 dots and 24 dots each side. */
    const val PRINT_DOTS = 384
    const val MARGIN_DOTS = 24
    const val PAPER_DOTS = PRINT_DOTS + 2 * MARGIN_DOTS

    /** Blank paper fed past the tear bar after each fax. */
    const val TAIL_DOTS = 56f

    /** Dots a second: about 25 mm/s at 8 dots/mm, a calm thermal printer. */
    const val DOTS_PER_SECOND = 200f

    val slotHeight = 64.dp

    /** Blank paper above a fax, left by the feed after the one before it. */
    const val HEAD_DOTS = 16f

    /** The gap between two torn pieces, and the lip of paper above the slot. */
    val TEAR = 28.dp
    /** Between a fax's paper and its print status under it. */
    val STATUS_GAP = 8.dp
    val LIP = 12.dp

    /** What the roll shows (docs/plans/2026-12-13-sent-faxes.md). */
    enum class Mode(val label: String) { RECEIVED("RECEIVED"), SENT("SENT") }

    /** Set by the debug `roll` extra to open on SENT. */
    @Volatile var startMode: Mode = Mode.RECEIVED

    /**
     * Where a scroll that would stop at [proposed] comes to rest. Each piece's
     * top is a detent, placed half a gap ([tearPx]) below the status bar
     * ([insetPx]; the roll runs on under it) so the torn edge shows; so is the bottom of the roll, at the slot. A rest
     * within [capture] of a detent moves to the nearest one; any other rest
     * stays, so a fax taller than the screen can still be read down its length.
     */
    fun detent(proposed: Float, tops: Collection<Float>, bottom: Float, capture: Float, tearPx: Float, insetPx: Float = 0f): Float {
        val stops = tops.map { (it - insetPx - tearPx / 2).coerceIn(0f, bottom) } + bottom
        val nearest = stops.minByOrNull { abs(it - proposed) } ?: return proposed
        return if (abs(nearest - proposed) <= capture) nearest else proposed
    }

    fun label(fax: SentFax): String = buildList {
        add("FAX SENT")
        add(fax.ref)
        fax.recipients.forEach { add("TO ${it.display} ${ReceiptLine.status(it)}") }
    }.joinToString(" ")

    fun label(fax: SavedFax): String = buildList {
        add("FAX")
        fax.from?.name?.let { add("FROM $it") }
        fax.ref?.let { add(it) }
    }.joinToString(" ")
}

@Composable
fun RollScreen(
    machine: Machine,
    onSetup: () -> Unit,
    onCompose: () -> Unit,
    onReply: (Party) -> Unit = {},
    onAddSender: (Party) -> Unit = {},
    onSendAgain: (SentFax) -> Unit = {},
    onForward: (SavedFax) -> Unit = {},
) {
    val faxes by machine.faxes.collectAsState()
    val printing by machine.printing.collectAsState()
    val queue by machine.queue.collectAsState()
    val context = LocalContext.current
    val printer = remember { Printer.get(context) }
    val printers by printer.printers.collectAsState()
    val jobs by printer.jobs.collectAsState()
    val hours24 = android.text.format.DateFormat.is24HourFormat(LocalContext.current)
    val view = LocalView.current
    val density = LocalDensity.current
    val ground = if (isSystemInDarkTheme()) Palette.groundDark else Palette.ground
    val sent by machine.sent.collectAsState()
    val hd by machine.hdPreviews.collectAsState()
    val hdImages by machine.hdImages.collectAsState()
    var mode by rememberSaveable { mutableStateOf(Roll.startMode) }
    LaunchedEffect(mode) { if (mode == Roll.Mode.SENT) machine.refreshSent() }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { if (mode == Roll.Mode.SENT) machine.refreshSent() }
    // A fax sent from here, as SEND AGAIN does, is drawn without leaving SENT.
    val undrawn = sent.filter { !it.isRendered }.map { it.id }
    LaunchedEffect(mode, undrawn) { if (mode == Roll.Mode.SENT && undrawn.isNotEmpty()) machine.drawSent() }
    // A fax coming in is shown coming in.
    LaunchedEffect(printing?.id) { if (printing != null) mode = Roll.Mode.RECEIVED }
    // The fax just sent, and its rows, with blank rows after them, out of the slot.
    val arriving by machine.arriving.collectAsState()
    var sentRows by remember(arriving) { mutableFloatStateOf(0f) }
    LaunchedEffect(arriving) { if (arriving != null) mode = Roll.Mode.SENT }
    // Drawn: it comes out at the printer's pace. The line sounds; the printer does not.
    LaunchedEffect(sent.firstOrNull { it.id == arriving && it.isRendered }?.id) {
        val fax = sent.firstOrNull { it.id == arriving && it.isRendered } ?: return@LaunchedEffect
        val total = (machine.image(fax)?.rows() ?: fax.rows()) + Roll.TAIL_DOTS
        val reduceMotion = Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        if (!reduceMotion) {
            val start = withFrameNanos { it }
            while (sentRows < total) sentRows = minOf(total, (withFrameNanos { it } - start) / 1e9f * Roll.DOTS_PER_SECOND)
        }
        logInfo(Tag.DEBUG, "Fed sent ${fax.id}, ${total.roundToInt()} rows, reduce motion $reduceMotion")
        machine.arrived(fax.id)
    }

    var printedRows by remember { mutableFloatStateOf(0f) }
    var tailRows by remember { mutableFloatStateOf(0f) }

    // Feeding: the handshake, then rows at the printer's pace, then the cut.
    LaunchedEffect(printing?.id) {
        val fax = printing ?: return@LaunchedEffect
        val rows = fax.rows(Roll.PRINT_DOTS)
        printedRows = 0f
        tailRows = 0f
        val sounds = PrinterSounds.get(context)
        val reduceMotion = Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        sounds.handshake()
        logInfo(Tag.DEBUG, "Printing ${fax.id}, ${rows.roundToInt()} rows, reduce motion $reduceMotion")
        delay(sounds.handshakeMs)
        if (reduceMotion) {
            printedRows = rows
            tailRows = Roll.TAIL_DOTS
        } else {
            sounds.startMotor()
            view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
            val total = rows + Roll.TAIL_DOTS
            val start = withFrameNanos { it }
            try {
                while (true) {
                    val now = withFrameNanos { it }
                    val fed = minOf(total, (now - start) / 1e9f * Roll.DOTS_PER_SECOND)
                    printedRows = minOf(fed, rows)
                    tailRows = maxOf(0f, fed - rows)
                    if (fed >= total) break
                }
            } finally {
                sounds.stopMotor()
            }
        }
        sounds.cut()
        view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
        logInfo(Tag.DEBUG, "Printed ${fax.id}")
        delay(400)
        machine.finishedPrinting()
    }

    BoxWithConstraints(Modifier.fillMaxSize().background(ground)) {
        val widthPx = with(density) { maxWidth.toPx() }
        val gutterPx = with(density) { 24.dp.toPx() }
        // The paper fills the width, in whole device pixels.
        val paperWidthPx = floor(maxOf(0f, widthPx - gutterPx))
        // Device pixels per dot.
        val ppd = paperWidthPx / Roll.PAPER_DOTS
        val paperWidth = with(density) { paperWidthPx.toDp() }
        val viewport = maxHeight - Roll.slotHeight
        val scroll = rememberScrollState()
        // The top of each piece, in the scroll content's pixels: the detents.
        val tops = remember { mutableStateMapOf<String, Float>() }
        val tearPx = with(density) { Roll.TEAR.toPx() }
        val capturePx = with(density) { viewport.toPx() } / 4
        val statusBarPx = WindowInsets.statusBars.getTop(density).toFloat()
        val decay = rememberSplineBasedDecay<Float>()
        val fling = remember(decay, scroll, tearPx, capturePx, statusBarPx) {
            DetentFling(scroll, decay) { proposed ->
                Roll.detent(proposed, tops.values, scroll.maxValue.toFloat(), capturePx, tearPx, statusBarPx)
            }
        }
        // Stay at the slot: the roll grows upward.
        LaunchedEffect(scroll.maxValue, mode) { scroll.scrollTo(scroll.maxValue) }

        val waiting = queue.map { it.id }.toSet()
        val shown = faxes.filter { it.id !in waiting }

        Box(Modifier.fillMaxSize().padding(bottom = Roll.slotHeight).navigationBarsPadding().verticalScroll(scroll, flingBehavior = fling)) {
            // The roll ends at the lip, but scrolls on behind it into the slot.
            Column(
                Modifier.fillMaxWidth().heightIn(min = viewport).padding(bottom = Roll.LIP),
                verticalArrangement = androidx.compose.foundation.layout.Arrangement.Bottom,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                if (mode == Roll.Mode.SENT) {
                    if (sent.isEmpty()) {
                        Text(
                            "NO FAXES SENT",
                            style = MaterialTheme.typography.labelSmall,
                            color = Color(0xFF737373),
                            modifier = Modifier.padding(bottom = 24.dp).testTag("sent-empty"),
                        )
                    }
                    for (fax in sent) {
                        val job = jobs[fax.id]
                        val isArriving = arriving == fax.id
                        SentPiece(
                            // It comes out in SD, at the length the feed was timed for.
                            image = hdImages["sent-${fax.id}"]?.takeIf { !isArriving } ?: machine.image(fax),
                            fax = fax,
                            ppd = ppd,
                            paperWidth = paperWidth,
                            fedRows = if (isArriving) sentRows else null,
                            status = PrintOnce.line(job, hours24 = hours24),
                            printing = job?.state == PrintJob.State.PRINTING,
                            print = if (fax.isRendered) PrintMenu(printer, printers.any { it.enabled }, { printer.printLater(fax) }, { printer.printTo(fax, it) }) else null,
                            canSendAgain = { machine.sentStore.hasSource(fax) },
                            onSendAgain = { onSendAgain(fax) },
                            onDelete = { machine.delete(fax) },
                            modifier = Modifier.pieceTop("sent-${fax.id}", tops).hdPreview(hd && !isArriving) { machine.showHd(fax) },
                        )
                    }
                }
                if (mode == Roll.Mode.RECEIVED) for (fax in shown) {
                    val isPrinting = printing?.id == fax.id
                    // It prints in SD, at the length the feed was timed for.
                    val image = hdImages[fax.id]?.takeIf { !isPrinting } ?: machine.image(fax)
                    val rows = image?.rows() ?: fax.rows()
                    FaxPiece(
                        image = image,
                        rows = rows,
                        fax = fax,
                        ppd = ppd,
                        paperWidth = paperWidth,
                        visibleRows = if (isPrinting) minOf(printedRows, rows) else rows,
                        tailRows = if (isPrinting) tailRows else Roll.TAIL_DOTS,
                        printing = isPrinting,
                        status = if (isPrinting) null else PrintOnce.line(jobs[fax.id], hours24 = hours24),
                        print = if (jobs[fax.id]?.state == PrintJob.State.PRINTING || printers.isEmpty()) null
                        else PrintMenu(printer, printers.any { it.enabled }, { printer.printLater(fax) }, { printer.printTo(fax, it) }),
                        onDelete = if (jobs[fax.id]?.state == PrintJob.State.PRINTING) null else ({ machine.delete(fax) }),
                        onReply = onReply,
                        onAddSender = onAddSender,
                        canForward = { jobs[fax.id]?.state != PrintJob.State.PRINTING && machine.store.hasSource(fax.id) },
                        onForward = { onForward(fax) },
                        modifier = Modifier.pieceTop("fax-${fax.id}", tops).hdPreview(hd && !isPrinting) { machine.showHd(fax) },
                    )
                }
            }
        }
        // Pieces no longer on the roll are no longer detents.
        val onRoll = if (mode == Roll.Mode.SENT) sent.map { "sent-${it.id}" } else shown.map { "fax-${it.id}" }
        LaunchedEffect(onRoll) { tops.keys.retainAll(onRoll.toSet()) }
        Column(Modifier.fillMaxWidth().align(Alignment.BottomCenter), horizontalAlignment = Alignment.CenterHorizontally) {
            Lip(paperWidth, joined = if (mode == Roll.Mode.RECEIVED) printing != null else arriving != null)
            Slot(
                paperWidth = paperWidth,
                onSetup = onSetup,
                onCompose = onCompose,
                mode = mode,
                onMode = { mode = it },
            )
        }
    }
}

/** A picture's height in the roll's dots, whatever its resolution. */
private fun Bitmap.rows(): Float = height.toFloat() * Roll.PRINT_DOTS / maxOf(1, width)

/** Asks for a fax's HD drawing once any of it is on screen. */
private fun Modifier.hdPreview(on: Boolean, draw: () -> Unit): Modifier =
    if (on) onGloballyPositioned { if (it.boundsInWindow().height > 0) draw() } else this

/** Records this piece's top, in the roll column's pixels, under [id]. */
private fun Modifier.pieceTop(id: String, tops: MutableMap<String, Float>): Modifier =
    onPlaced { tops[id] = it.positionInParent().y }

/**
 * A fling on the roll: the usual decay, except that where it would come to
 * rest near a detent ([Roll.detent]) it springs there instead. A drag let go
 * with no speed is a fling of zero, so it settles the same way.
 */
private class DetentFling(
    private val scroll: androidx.compose.foundation.ScrollState,
    private val decay: DecayAnimationSpec<Float>,
    private val settle: (Float) -> Float,
) : FlingBehavior {
    override suspend fun ScrollScope.performFling(initialVelocity: Float): Float {
        val start = scroll.value.toFloat()
        val natural = (start + decay.calculateTargetValue(0f, initialVelocity)).coerceIn(0f, scroll.maxValue.toFloat())
        val target = settle(natural)
        var left = initialVelocity
        if (target == natural) {
            // No detent near: decay as usual.
            if (abs(initialVelocity) < 1f) return initialVelocity
            var last = 0f
            AnimationState(0f, initialVelocity).animateDecay(decay) {
                val delta = value - last
                val consumed = scrollBy(delta)
                last = value
                left = velocity
                if (abs(delta - consumed) > 0.5f) cancelAnimation()
            }
            return left
        }
        var last = start
        AnimationState(start, initialVelocity).animateTo(target, spring(stiffness = Spring.StiffnessMediumLow)) {
            val delta = value - last
            val consumed = scrollBy(delta)
            last = value
            if (abs(delta - consumed) > 0.5f) cancelAnimation()
        }
        return 0f
    }
}

/**
 * The paper still inside the printer: a lip above the slot that stays put
 * while the roll scrolls. Torn where the last fax came off; while a fax
 * prints ([joined]), the fax's piece runs into it with no edge between them.
 */
@Composable
private fun Lip(paperWidth: Dp, joined: Boolean) {
    // Clipped to its own height, so its shadow never falls on the paper above.
    Box(Modifier.width(paperWidth + 16.dp).height(Roll.LIP).clipToBounds(), contentAlignment = Alignment.TopCenter) {
        Piece(TornPaperShape(top = !joined, bottom = false)) {
            Spacer(Modifier.width(paperWidth).height(Roll.LIP).background(Palette.paper))
        }
    }
}

/** One piece of paper, with its soft shadow. */
@Composable
private fun Piece(shape: TornPaperShape, content: @Composable () -> Unit) {
    Box(
        Modifier
            .shadow(3.dp, shape, clip = false, ambientColor = Color.Black.copy(alpha = 0.22f), spotColor = Color.Black.copy(alpha = 0.22f))
            .background(Palette.paper, shape)
            .clip(shape),
    ) { content() }
}

/**
 * Each fax is its own piece, torn from the one after it. The one printing is
 * still on the roll: its piece runs down into the lip, as tall as the torn
 * piece and the gap will be, so nothing moves when it is cut.
 */
@Composable
private fun FaxPiece(
    image: Bitmap?,
    /** The sheet's height in the roll's dots. */
    rows: Float,
    fax: SavedFax,
    ppd: Float,
    paperWidth: Dp,
    visibleRows: Float,
    tailRows: Float,
    printing: Boolean,
    /** Where its print job stands, shown under the paper; null with none. */
    status: String?,
    print: PrintMenu?,
    /** DELETE, last in the menu; null while its print job is printing. */
    onDelete: (() -> Unit)?,
    onReply: (Party) -> Unit,
    onAddSender: (Party) -> Unit,
    /** Whether what it was drawn from is kept and it is not printing; asked each time the menu opens. */
    canForward: () -> Boolean,
    onForward: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current
    val view = LocalView.current
    val imageBitmap = remember(image) { image?.asImageBitmap() }
    // One long-press menu per fax: REPLY and ADD SENDER when the sender has a
    // handle, FORWARD while its source is kept, PRINT when a printer is attached,
    // DELETE last. No `...` button.
    val sender = fax.from?.takeIf { it.handle != null }
    var menu by remember { mutableStateOf(false) }
    var pressAt by remember { mutableStateOf(Offset.Zero) }
    val press = if ((sender == null && print == null && onDelete == null) || printing) Modifier else Modifier.pointerInput(fax.id) {
        detectTapGestures(onLongPress = {
            view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            pressAt = it
            menu = true
        })
    }
    val description = Roll.label(fax)
    // On screen with the app in front for a second: VIEWED, for the sender
    // (docs/plans/2026-12-20-viewed-printed.md, decision 3).
    val machine = Machine.get(LocalContext.current)
    DisposableEffect(fax.id) { onDispose { machine.sheet(fax.id, false) } }
    val seen = Modifier.onGloballyPositioned { c ->
        val b = c.boundsInWindow()
        val shown = c.size.height > 0 && b.height >= minOf(c.size.height * 0.25f, view.height * 0.25f)
        machine.sheet(fax.id, shown)
    }
    Column(modifier.then(seen).padding(bottom = if (printing) 0.dp else Roll.TEAR), horizontalAlignment = Alignment.CenterHorizontally) {
    Box(Modifier.semantics { contentDescription = description }.then(press)) {
        Piece(TornPaperShape(top = true, bottom = !printing)) {
            Column(Modifier.width(paperWidth)) {
                Spacer(Modifier.height(with(density) { (Roll.HEAD_DOTS * ppd).roundToInt().toDp() }))
                val visiblePx = (visibleRows * ppd).roundToInt()
                Canvas(
                    Modifier
                        .width(paperWidth)
                        .height(with(density) { visiblePx.toDp() })
                        .clipToBounds(),
                ) {
                    if (imageBitmap != null) {
                        // The sheet's top at the top; rows not yet out of the slot are clipped.
                        drawImage(
                            image = imageBitmap,
                            srcOffset = IntOffset.Zero,
                            srcSize = IntSize(imageBitmap.width, imageBitmap.height),
                            dstOffset = IntOffset((Roll.MARGIN_DOTS * ppd).roundToInt(), 0),
                            dstSize = IntSize((Roll.PRINT_DOTS * ppd).roundToInt(), (rows * ppd).roundToInt()),
                            filterQuality = FilterQuality.Low,
                        )
                    }
                }
                val tail = with(density) { (tailRows * ppd).roundToInt().toDp() } + if (printing) Roll.TEAR else 0.dp
                Spacer(Modifier.width(paperWidth).height(tail))
            }
        }
        if (sender != null || print != null || onDelete != null) {
            // Anchored at the press point: a zero-size box there, the menu below it (or above, near the slot).
            Box(Modifier.offset { IntOffset(pressAt.x.roundToInt(), pressAt.y.roundToInt()) }.size(0.dp)) {
                FaxMenu(menu, { menu = false }, print, onDelete) {
                    if (sender != null) {
                        MenuItem("REPLY", R.drawable.ic_menu_reply, { menu = false; onReply(sender) })
                        MenuItem("ADD SENDER", R.drawable.ic_menu_person_add, { menu = false; onAddSender(sender) })
                    }
                    if (remember { canForward() }) {
                        MenuItem("FORWARD", R.drawable.ic_menu_forward, { menu = false; onForward() }, Modifier.testTag("menu-forward"))
                    }
                }
            }
        }
    }
    // Under the paper, not on it: where the fax's print job stands.
    if (status != null) {
        Text(
            status,
            style = MaterialTheme.typography.labelSmall,
            color = Color(0xFF737373),
            textAlign = TextAlign.Center,
            modifier = Modifier.width(paperWidth).padding(top = Roll.STATUS_GAP).testTag("fax-print-status"),
        )
    }
    }
}

/** What a fax's menu needs to print it: PRINT, when a printer is [on], and PRINT TO. */
private class PrintMenu(val printer: Printer, val on: Boolean, val print: () -> Unit, val printTo: (String) -> Unit)

/**
 * A fax's long-press menu: [first], then PRINT with the printer it would go to now under it,
 * PRINT TO, and DELETE. PRINT TO turns the open menu into the list of printers, on or off;
 * Material has no menu beside a menu (docs/plans/2026-12-29-print-to-menu.md).
 */
@Composable
private fun FaxMenu(open: Boolean, close: () -> Unit, print: PrintMenu?, onDelete: (() -> Unit)?, first: @Composable () -> Unit = {}) {
    DropdownMenu(expanded = open, onDismissRequest = close) {
        // Composed anew each time it opens: on its first page, with the printers as they are then.
        var choosing by remember { mutableStateOf(false) }
        val choices = remember { print?.printer?.printToChoices().orEmpty() }
        if (choosing && print != null) {
            for (c in choices) {
                MenuItem(c.name, null, { close(); print.printTo(c.address) }, Modifier.testTag("menu-print-to-printer"), subtitle = c.detail)
            }
        } else {
            first()
            if (print != null && print.on) {
                val target = remember { print.printer.printTarget() }
                MenuItem("PRINT", R.drawable.ic_menu_print, { close(); print.print() }, Modifier.testTag("menu-print"), subtitle = target)
            }
            if (print != null && choices.isNotEmpty()) {
                MenuItem("PRINT TO…", R.drawable.ic_menu_print, { choosing = true }, Modifier.testTag("menu-print-to"))
            }
            if (onDelete != null) DeleteItem { close(); onDelete() }
        }
    }
}

/** DELETE: last in a fax's menu, in the error colour, at once with no confirmation (print-and-delete plan, decision 3). */
@Composable
private fun DeleteItem(onClick: () -> Unit) {
    MenuItem("DELETE", R.drawable.ic_menu_delete, onClick, Modifier.testTag("menu-delete"), destructive = true)
}

/**
 * A fax this phone sent: the sheet as drawn, and under the paper who it went to and how far it
 * got. A long press offers SEND AGAIN (while what it was sent from is kept,
 * docs/plans/2026-12-29-forward-and-resend.md), PRINT (when a printer is attached and the sheet is
 * drawn) and DELETE (docs/plans/2026-12-21-print-and-delete.md). One just sent comes out of the
 * slot as a fax that prints does ([FaxPiece]), with no menu and no lines under it until it is out.
 */
@Composable
private fun SentPiece(
    image: Bitmap?,
    fax: SentFax,
    ppd: Float,
    paperWidth: Dp,
    /** The rows, with the blank ones after them, out of the slot; null once it is off the roll. */
    fedRows: Float?,
    /** Where its print job stands, shown under the paper above the TO lines; null with none. */
    status: String?,
    printing: Boolean,
    print: PrintMenu?,
    /** Whether its HTML and photos are still kept; asked each time the menu opens. */
    canSendAgain: () -> Boolean,
    onSendAgain: () -> Unit,
    onDelete: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current
    val view = LocalView.current
    val imageBitmap = remember(image) { image?.asImageBitmap() }
    val rows = image?.rows() ?: fax.rows()
    val description = Roll.label(fax)
    val hours24 = android.text.format.DateFormat.is24HourFormat(LocalContext.current)
    var menu by remember { mutableStateOf(false) }
    var pressAt by remember { mutableStateOf(Offset.Zero) }
    // No menu while it prints: PRINT and DELETE both wait for it.
    val arriving = fedRows != null
    val visibleRows = minOf(fedRows ?: rows, rows)
    val tailRows = if (fedRows == null) Roll.TAIL_DOTS else maxOf(0f, fedRows - rows)
    val press = if (printing || arriving) Modifier else Modifier.pointerInput(fax.id) {
        detectTapGestures(onLongPress = {
            view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            pressAt = it
            menu = true
        })
    }
    Column(modifier.padding(bottom = if (arriving) 0.dp else Roll.TEAR).semantics { contentDescription = description }.testTag("sent-fax")) {
        Box(press) {
        Piece(TornPaperShape(top = true, bottom = !arriving)) {
            Column(Modifier.width(paperWidth)) {
                Spacer(Modifier.height(with(density) { (Roll.HEAD_DOTS * ppd).roundToInt().toDp() }))
                if (imageBitmap != null) {
                    // Rows not yet out of the slot are clipped.
                    Canvas(Modifier.width(paperWidth).height(with(density) { (visibleRows * ppd).roundToInt().toDp() }).clipToBounds()) {
                        drawImage(
                            image = imageBitmap,
                            srcOffset = IntOffset.Zero,
                            srcSize = IntSize(imageBitmap.width, imageBitmap.height),
                            dstOffset = IntOffset((Roll.MARGIN_DOTS * ppd).roundToInt(), 0),
                            dstSize = IntSize((Roll.PRINT_DOTS * ppd).roundToInt(), (rows * ppd).roundToInt()),
                            filterQuality = FilterQuality.Low,
                        )
                    }
                } else if (!arriving) {
                    Box(Modifier.width(paperWidth).height(80.dp), contentAlignment = Alignment.Center) {
                        Text(fax.ref, style = MaterialTheme.typography.labelSmall, color = Color(0xFF737373))
                    }
                }
                Spacer(Modifier.height(with(density) { (tailRows * ppd).roundToInt().toDp() } + if (arriving) Roll.TEAR else 0.dp))
            }
        }
        Box(Modifier.offset { IntOffset(pressAt.x.roundToInt(), pressAt.y.roundToInt()) }.size(0.dp)) {
            FaxMenu(menu, { menu = false }, print, onDelete) {
                if (remember { canSendAgain() }) {
                    MenuItem("SEND AGAIN", R.drawable.ic_menu_send_again, { menu = false; onSendAgain() }, Modifier.testTag("menu-send-again"))
                }
            }
        }
        }
        // Under the paper, not on it: where its print job stands (decision 2), then who it went to and how far it got.
        if (status != null) {
            Text(
                status,
                style = MaterialTheme.typography.labelSmall,
                color = Color(0xFF737373),
                textAlign = TextAlign.Center,
                modifier = Modifier.width(paperWidth).padding(top = Roll.STATUS_GAP).testTag("sent-print-status"),
            )
        }
        if (!arriving) Column(
            Modifier
                .width(paperWidth)
                .padding(top = Roll.STATUS_GAP)
                .padding(horizontal = with(density) { (Roll.MARGIN_DOTS * ppd).roundToInt().toDp() }),
            verticalArrangement = androidx.compose.foundation.layout.Arrangement.spacedBy(3.dp),
        ) {
            for (r in fax.recipients) {
                // The status goes under a name and address too long to share its line.
                FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = androidx.compose.foundation.layout.Arrangement.SpaceBetween) {
                    Text(
                        "TO ${r.display}",
                        fontFamily = FontFamily.Monospace, fontSize = 10.sp, color = Color(0xFF737373),
                        maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(end = 8.dp),
                    )
                    Text(
                        ReceiptLine.status(r, hours24 = hours24),
                        fontFamily = FontFamily.Monospace, fontSize = 10.sp, color = Color(0xFF737373),
                        fontWeight = if (r.status.step > 0) FontWeight.Medium else FontWeight.SemiBold,
                        modifier = Modifier.testTag("sent-status"),
                    )
                }
            }
        }
    }
}

/** RECEIVED | SENT: two segments in the housing, the closest Compose match to the iOS segmented control. */
@Composable
private fun ModeSwitch(mode: Roll.Mode, onMode: (Roll.Mode) -> Unit, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(8.dp)
    Row(
        modifier
            .clip(shape)
            // The housing is dark: the switch is too.
            .background(Color(0xFF2C2C2E))
            .border(1.dp, Color(0xFF1C1C1E), shape)
            .padding(2.dp)
            .testTag("roll-mode"),
    ) {
        for (m in Roll.Mode.entries) {
            val on = m == mode
            Box(
                Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .background(if (on) Color(0xFF636366) else Color.Transparent)
                    .clickable(role = Role.Tab) { onMode(m) }
                    .semantics { selected = on }
                    .padding(horizontal = 14.dp, vertical = 6.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    m.label,
                    fontSize = 11.sp,
                    fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium,
                    color = if (on) Color.White else Color(0xFFD1D1D6),
                    letterSpacing = 0.5.sp,
                )
            }
        }
    }
}

@Composable
private fun Slot(
    paperWidth: Dp,
    onSetup: () -> Unit,
    onCompose: () -> Unit,
    mode: Roll.Mode,
    onMode: (Roll.Mode) -> Unit,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(topStart = 14.dp, topEnd = 14.dp))
            .background(Palette.housing)
            .navigationBarsPadding()
            .height(Roll.slotHeight),
    ) {
        // The tear bar: a serrated edge across the paper's path.
        Canvas(Modifier.align(Alignment.TopCenter).width(paperWidth + 16.dp).height(6.dp).offset(y = (-3).dp)) {
            val tooth = 5.dp.toPx()
            val p = Path()
            p.moveTo(0f, size.height)
            var x = 0f
            while (x < size.width) {
                p.lineTo(x + tooth / 2, 0f)
                p.lineTo(minOf(size.width, x + tooth), size.height)
                x += tooth
            }
            p.close()
            drawPath(p, Color(0xFF8C8C8C))
        }
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 10.dp).padding(top = 10.dp),
            horizontalArrangement = androidx.compose.foundation.layout.Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onCompose) {
                Icon(Icons.Filled.Edit, contentDescription = "SEND A FAX", tint = Color(0xFF737373), modifier = Modifier.size(20.dp))
            }
            ModeSwitch(mode, onMode)
            IconButton(onClick = onSetup) {
                Icon(Icons.Filled.Settings, contentDescription = "FAX NUMBER", tint = Color(0xFF737373), modifier = Modifier.size(20.dp))
            }
        }
    }
}
