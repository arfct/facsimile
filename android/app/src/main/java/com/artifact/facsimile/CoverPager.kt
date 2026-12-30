package com.artifact.facsimile

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.PagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.ExperimentalTextApi
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.Instant
import kotlin.math.roundToInt

/**
 * What a form is drawn from: the FAX sheet's recipient, this machine and the
 * check boxes ticked, as the server would put them in the transmission. The
 * RE line, the message and the photos are not here: the sheet sets them
 * itself, over and under the drawn form ([SheetPage]). The same as
 * `CoverInput` in ios/ShareUI/CoverPreview.swift.
 */
data class CoverInput(
    val toName: String?,
    val toNumber: String?,
    val fromName: String?,
    val fromNumber: String?,
    val fromHandle: String?,
    val checks: Set<String> = emptySet(),
    /** The fax this one is a cover over; it is drawn under every form, and counted. */
    val attached: AttachedFax? = null,
) {
    /** The transmission `render()` takes. The ref is empty: the server gives one only when the fax is sent. */
    fun transmission(form: FaxForm, date: Instant): JSONObject = transmission(html(form), 0, date)

    /** What `render()` takes for [form]: its transmission and the photos, which are the attached fax's. */
    fun drawing(form: FaxForm, date: Instant, self: Boolean = false): Pair<JSONObject, List<String>> {
        if (attached == null) return transmission(form, date) to emptyList()
        val out = attached.preview(html(form))
        return transmission(out.html, out.photos.size, date, self) to out.photos.map { FaxRenderer.dataUrl(it.data, it.type) }
    }

    /**
     * The same for a payload of its own, [html] with [photos] photos: an attached fax
     * ([AttachedFax]). [self] draws the content alone, as a self send prints.
     */
    fun transmission(html: String, photos: Int, date: Instant, self: Boolean = false): JSONObject = JSONObject().apply {
        put("id", "preview")
        put("ref", "")
        put("from", party(fromName, fromNumber, fromHandle))
        put("to", party(toName, toNumber, null))
        put("date", date.toString())
        put("html", html)
        put("photos", photos)
        if (self) put("self", true)
    }

    /**
     * The payload a form is drawn from: the form and its ticked boxes, a
     * blank RE line where the form prints one, and a blank message. STANDARD
     * sets its MESSAGE label on the message's first line, so with no line at
     * all the message would be drawn lower than it prints. NONE has one only
     * over an attached fax, as an empty cover is not drawn.
     */
    fun html(form: FaxForm): String =
        Payload.html(form, if (form != FaxForm.NONE && form.printsRe) BLANK_RE else null, if (form != FaxForm.NONE || attached != null) BLANK_RE else null, emptyList(), checks)

    private fun party(name: String?, number: String?, handle: String?) = JSONObject().apply {
        name?.let { put("name", it) }
        number?.let { put("number", it) }
        handle?.let { put("handle", it) }
    }

    companion object {
        /**
         * Stands for the RE line and the message while the form is drawn, so
         * the form keeps their rows and leaves them blank for the fields.
         */
        const val BLANK_RE = Payload.BLANK

        fun of(recipient: Recipient?, config: MachineConfig?, checks: Set<String> = emptySet(), attached: AttachedFax? = null) = CoverInput(
            toName = recipient?.name?.uppercase(),
            toNumber = recipient?.let { if (it.handle != null) it.number.uppercase() else SentStatus.mask(it.number) },
            fromName = config?.name?.uppercase(),
            // The account's default when it is known (linked numbers), else the number claimed.
            fromNumber = config?.fromNumber?.let { SentStatus.mask(it) },
            fromHandle = config?.fromHandle,
            checks = checks,
            attached = attached,
        )
    }
}

/**
 * A form drawn empty, 1-bit, one pixel per dot, and where its fields are. Under
 * a cover the attached fax follows in the same picture, past the fields' height.
 */
class DrawnSheet(val image: ImageBitmap, val fields: SheetFields) {
    companion object {
        /** Draws [form] from [input], [dots] wide, with the bundled renderer. Null when the picture does not decode. */
        suspend fun draw(context: Context, form: FaxForm, input: CoverInput, date: Instant, dots: Int, self: Boolean = false): DrawnSheet? {
            val (transmission, photos) = withContext(Dispatchers.Default) { input.drawing(form, date, self) }
            val result = FaxRenderer.render(context, transmission, photos, dots, probe = SheetFields.PROBE)
            val bitmap = withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(result.png, 0, result.png.size) } ?: return null
            // A sheet whose fields did not come back is shown whole, with the content under it.
            val fields = SheetFields.decode(result.probe) ?: SheetFields(bitmap.width.toDouble(), bitmap.height.toDouble())
            return DrawnSheet(bitmap.asImageBitmap(), fields)
        }
    }
}

/**
 * The drawn forms of one FAX sheet, [dots] wide: SD, or HD with
 * HD PREVIEWS on ([PreviewDots]). Only the forms asked for (the page shown
 * and its neighbours) are drawn, one at a time, the page shown first, with
 * [FaxRenderer] and the bundled renderer page; the rest are dropped. A form
 * is drawn again only when the recipient or a check box changes: typing and
 * photos never wait on the renderer.
 */
class CoverPreviews(private val context: Context, private val scope: CoroutineScope, val dots: Int = PrinterRaster.WIDTH) {
    val sheets = mutableStateMapOf<FaxForm, DrawnSheet>()
    val failed = mutableStateMapOf<FaxForm, Boolean>()

    private val drawnFrom = mutableMapOf<FaxForm, CoverInput>()
    private var input: CoverInput? = null
    private var wanted: List<FaxForm> = emptyList()
    private var running = false
    private val date = Instant.now()

    /** Asks for [current] and its neighbours to be drawn from [input]. */
    fun show(current: FaxForm, input: CoverInput) {
        val order = near(current)
        wanted = order
        this.input = input
        for (f in sheets.keys.toList()) if (f !in order) { sheets.remove(f); drawnFrom.remove(f) }
        for (f in failed.keys.toList()) if (f !in order) { failed.remove(f); drawnFrom.remove(f) }
        pump()
    }

    private fun next(): FaxForm? {
        val input = input ?: return null
        return wanted.firstOrNull { drawnFrom[it] != input }
    }

    private fun pump() {
        if (running) return
        running = true
        scope.launch {
            try {
                while (true) {
                    val form = next() ?: break
                    val input = input ?: break
                    draw(form, input)
                }
            } finally {
                running = false
            }
        }
    }

    private suspend fun draw(form: FaxForm, input: CoverInput) {
        try {
            val drawn = DrawnSheet.draw(context, form, input, date, dots)
            drawnFrom[form] = input
            failed.remove(form)
            if (form !in wanted) return
            sheets[form] = drawn ?: return
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.SHARE, "Preview of ${form.id} failed: ${e.message}")
            drawnFrom[form] = input
            failed[form] = true
        }
    }

    companion object {
        /** How many pages either side of the one shown are drawn ahead. */
        const val REACH = 1

        /** The forms within reach of [current] in [all], [current] first. */
        fun near(current: FaxForm, all: List<FaxForm> = FaxForm.all): List<FaxForm> {
            val i = all.indexOf(current).coerceAtLeast(0)
            val order = mutableListOf(current)
            for (d in 1..REACH) {
                if (i + d < all.size) order += all[i + d]
                if (i - d >= 0) order += all[i - d]
            }
            return order.distinct()
        }
    }
}

/**
 * What the sheet's inline fields edit. One is shared by every page of the
 * pager, so what is typed, ticked and attached on one form is on the next.
 */
class SheetEdit(
    val re: String,
    val onRe: (String) -> Unit,
    val message: String,
    val onMessage: (String) -> Unit,
    /** Text another app shared. It prints as it is, and no message is typed. */
    val shared: String,
    val photos: List<AttachedPhoto>,
    val dithers: DitherCache,
    val checks: Set<String>,
    val onChecks: (Set<String>) -> Unit,
    val onTo: () -> Unit,
    val onPhoto: (Int) -> Unit,
    /** Opens the CROP screen on a photo, from its long-press menu. */
    val onCropPhoto: (Int) -> Unit,
    val onRemovePhoto: (Int) -> Unit,
    /** Counts the photos added since the sheet opened; a new count scrolls the last photo into view. */
    val appended: Int,
    val enabled: Boolean,
    /** What is drawn and stuck on the sheet, the same on every page as the rest. */
    val board: MarksBoard,
    /** Where the page shown has its paper. */
    val frame: SheetFrame,
    /** Whether the marks have a place among the fax's photos. */
    val canMark: Boolean,
)

/**
 * The FORM pager, and the FAX sheet's compose surface: one page per cover
 * sheet, swiped sideways; the page shown is the form sent. Each page is the
 * form as it will print on the default printer, [dots] wide, with RE, the
 * message, the check boxes and the photos edited in place ([SheetPage]). As
 * iOS's `CoverPager`.
 */
@Composable
fun CoverPager(pager: PagerState, form: FaxForm, onForm: (FaxForm) -> Unit, input: CoverInput, edit: SheetEdit, dots: Int, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val previews = remember(dots) { CoverPreviews(context.applicationContext, scope, dots) }
    // The pages, in picker order, read once from the active manifest.
    val forms = remember { FaxForm.all }
    val latestInput by rememberUpdatedState(input)

    // The page shown is the form; a page change draws it (and its neighbours) at once.
    LaunchedEffect(pager) {
        snapshotFlow { pager.currentPage }.collect { page ->
            val f = forms[page]
            onForm(f)
            previews.show(f, latestInput)
        }
    }
    // A new recipient or a ticked box draws the forms again.
    LaunchedEffect(input) {
        previews.show(forms[pager.currentPage], input)
    }
    LaunchedEffect(form) {
        val page = forms.indexOf(form)
        if (page >= 0 && pager.currentPage != page && !pager.isScrollInProgress) pager.animateScrollToPage(page)
    }
    if (BuildConfig.DEBUG) {
        LaunchedEffect(Unit) {
            val fraction = DebugHooks.Compose.swipe ?: return@LaunchedEffect
            delay(2_500)
            pager.scrollToPage(pager.currentPage, fraction.coerceIn(-0.5f, 0.5f))
        }
    }

    HorizontalPager(
        state = pager,
        beyondViewportPageCount = 0,
        verticalAlignment = Alignment.Top,
        key = { forms[it].id },
        modifier = modifier.fillMaxWidth(),
    ) { page ->
        val f = forms[page]
        val drawn = previews.sheets[f]
        Box(Modifier.fillMaxSize().semantics { contentDescription = "FORM ${f.label}" }) {
            when {
                drawn != null -> SheetPage(drawn.image, drawn.fields, headed = f == FaxForm.NONE, edit = edit, active = page == pager.currentPage)
                // A form that could not be drawn is still written on, as the bare sheet.
                previews.failed[f] == true -> SheetPage(null, SheetFields.bare(dots), headed = true, edit = edit, active = page == pager.currentPage, note = "NO PREVIEW")
                else -> CircularProgressIndicator(Modifier.padding(top = 96.dp).size(24.dp).align(Alignment.TopCenter), color = Color.Black, strokeWidth = 2.dp)
            }
        }
    }
}

private val DOT = 6.dp
private val DOT_GAP = 6.dp

/** The dot nearest [x], of [count] dots [pitch] apart in a row that starts [inset] in. */
internal fun dotAt(x: Float, inset: Float, pitch: Float, count: Int): Int =
    ((x - inset) / pitch).toInt().coerceIn(0, count - 1)

/**
 * The name of the form shown, over a dot per form with its own filled; a tap
 * on a dot goes to its page. As iOS's `FormIndicator`. The row of dots takes
 * the tap, 48 dp tall with the name, and gives it to the nearest dot.
 */
@Composable
fun FormIndicator(form: FaxForm, forms: List<FaxForm>, onPage: (Int) -> Unit, modifier: Modifier = Modifier) {
    val latestOnPage by rememberUpdatedState(onPage)
    val current = forms.indexOf(form).coerceAtLeast(0)
    Column(
        modifier
            .heightIn(min = 48.dp)
            .pointerInput(forms.size) {
                val pitch = (DOT + DOT_GAP).toPx()
                // From the row's right edge, where the dots end; half a gap belongs to each dot.
                detectTapGestures { at ->
                    val start = size.width - 16.dp.toPx() - pitch * forms.size + DOT_GAP.toPx() / 2
                    if (at.x >= start) latestOnPage(dotAt(at.x, start, pitch, forms.size))
                }
            }
            .padding(horizontal = 16.dp),
        horizontalAlignment = Alignment.End,
        verticalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterVertically),
    ) {
        Text(
            form.label,
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            modifier = Modifier.semantics { contentDescription = "FORM ${form.label}" },
        )
        Row(
            Modifier.semantics { contentDescription = "PAGE ${current + 1} OF ${forms.size}" },
            horizontalArrangement = Arrangement.spacedBy(DOT_GAP),
        ) {
            val on = MaterialTheme.colorScheme.onBackground
            val off = MaterialTheme.colorScheme.secondary.copy(alpha = 0.35f)
            forms.forEachIndexed { i, _ -> Box(Modifier.size(DOT).background(if (i == current) on else off, CircleShape)) }
        }
    }
}

/**
 * The sheet of a self send: no form, the content alone inside the sheet's
 * padding, [dots] wide, edited in place like a form's page. As a cover, the
 * fax attached in [input] is drawn under it.
 */
@Composable
fun BareSheet(edit: SheetEdit, dots: Int, modifier: Modifier = Modifier, input: CoverInput? = null) {
    val context = LocalContext.current
    val date = remember { Instant.now() }
    val drawn by produceState<DrawnSheet?>(null, input, dots) {
        if (input?.attached == null) return@produceState
        try {
            value = DrawnSheet.draw(context.applicationContext, FaxForm.NONE, input, date, dots, self = true)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.SHARE, "Preview of the attached fax failed: ${e.message}")
        }
    }
    val fields = remember(dots) { SheetFields.bare(dots) }
    Box(modifier.fillMaxWidth().semantics { contentDescription = "SHEET" }) {
        SheetPage(drawn?.image, drawn?.fields ?: fields, headed = true, edit = edit, active = true)
    }
}

/** The paper's widest on a tablet, so that a good part of it is on screen. */
private val PAPER_MAX = 608.dp

/**
 * One sheet, scrolled down when it is tall: the drawn form cut at its
 * message, and between the two parts the content as it will print, at the
 * message's width: the message typed in place, then each photo dithered at
 * the dots it prints at. The RE line is typed on the form's RE row, or, on a
 * sheet with no form ([headed]), as the heading over the message. A form's
 * check boxes are ticked by a tap, and a tap where the recipient prints
 * opens TO. With no [image] the sheet is blank paper around the content.
 * Rows of [image] past the form's are the fax attached to it, which is locked.
 * The marks lie over it all; one past the sheet's end lengthens the sheet, as it prints.
 */
@Composable
private fun SheetPage(image: ImageBitmap?, fields: SheetFields, headed: Boolean, edit: SheetEdit, active: Boolean, note: String? = null) {
    val scroll = rememberScrollState()
    val own = remember { SheetFrame() }
    val frame = if (active) edit.frame else own
    Column(
        Modifier.fillMaxSize()
            .onPlaced { frame.page = it }
            .marksInput(edit.board, frame, scroll, enabled = edit.enabled, canMark = edit.canMark)
            .verticalScroll(scroll)
            .padding(horizontal = 16.dp, vertical = 12.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        BoxWithConstraints(Modifier.widthIn(max = PAPER_MAX).fillMaxWidth()) {
            val density = LocalDensity.current
            // The sheet fills the width, in SD and in HD.
            val fit = DotFit(fields.width.roundToInt(), constraints.maxWidth)
            // Screen pixels per dot.
            val s = fit.scale
            fun dp(dots: Double): Dp = with(density) { (dots * s).roundToInt().toDp() }
            /** Pixels for the drawn rows [from] to [to], as [SheetSlice] cuts them. */
            fun rowsPx(from: Double, to: Double): Int = fit.px(maxOf(0, to.roundToInt() - from.roundToInt()))
            var contentPx by remember { mutableIntStateOf(0) }
            val content = (contentPx / s).toDouble()
            // The sheet's own dots: the heading, the gaps and a missing message slot are set for that head.
            val dots = fields.width.roundToInt()
            val bare = remember(dots) { SheetFields.bare(dots).message!! }
            val message = fields.message
            val slot = message?.box ?: bare.box.copy(y = fields.height)
            val style = message?.style ?: bare.style

            Box(Modifier.fillMaxWidth().onPlaced { frame.paper = it }) {
            Column(Modifier.fillMaxWidth().background(Color.White).border(0.5.dp, Color.Black.copy(alpha = 0.15f))) {
                Column(Modifier.fillMaxWidth().atLeastMarks(edit.board)) {
                Box(Modifier.fillMaxWidth().heightPx(rowsPx(0.0, fields.cut))) {
                    if (image != null) SheetSlice(image, 0.0, fields.cut, Modifier.fillMaxSize())
                    SheetOverlays(fields, SheetFields.Part.TOP, headed, edit, s)
                }
                Box(Modifier.fillMaxWidth()) {
                    // A box around the message keeps its sides: the row under the cut, drawn the content's height.
                    // A bitmap of its own, so smoothing takes nothing from the rows either side of it.
                    val fill = remember(image, fields) { if (image != null && fields.slack > 0) sheetRow(image, fields.cut) else null }
                    if (fill != null) SheetSlice(fill, 0.0, 1.0, Modifier.matchParentSize())
                    // What prints beside the message's first line: STANDARD's MESSAGE label.
                    val line = message?.box?.maxY ?: fields.cut
                    if (image != null && line > fields.cut) SheetSlice(image, fields.cut, line, Modifier.fillMaxWidth().heightPx(rowsPx(fields.cut, line)))
                    Column(Modifier.padding(start = dp(slot.x)).width(dp(slot.w)).onSizeChanged { contentPx = it.height }) {
                        if (headed) {
                            InlineField(edit.re, edit.onRe, SheetFields.heading(dots), s, hint = "RE", label = "RE", singleLine = true, enabled = edit.enabled, modifier = Modifier.fillMaxWidth())
                            Spacer(Modifier.height(dp(SheetFields.headingGap(dots))))
                        }
                        if (edit.shared.isEmpty()) {
                            InlineField(edit.message, edit.onMessage, style, s, hint = "MESSAGE", label = "MESSAGE", singleLine = false, enabled = edit.enabled, modifier = Modifier.fillMaxWidth())
                        } else {
                            Text(edit.shared, style = style.compose(s))
                        }
                        edit.photos.forEachIndexed { index, photo ->
                            Spacer(Modifier.height(dp(SheetFields.photoGap(dots))))
                            // A photo prints the sheet's full width, outside the message's indent.
                            val fullPx = fit.widthPx
                            val indentPx = with(density) { dp(slot.x).roundToPx() }
                            SheetPhoto(photo, index, fit, edit, reveal = active && index == edit.photos.lastIndex,
                                modifier = Modifier.layout { measurable, constraints ->
                                    val placeable = measurable.measure(Constraints(minWidth = fullPx, maxWidth = fullPx, minHeight = 0, maxHeight = Constraints.Infinity))
                                    layout(constraints.maxWidth, placeable.height) { placeable.place(-indentPx, 0) }
                                })
                        }
                        if (edit.photos.isNotEmpty()) Spacer(Modifier.height(dp(SheetFields.photoGap(dots))))
                        note?.let { Text(it, color = Color.Gray, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 12.dp)) }
                    }
                }
                val resume = fields.resume(content)
                Box(Modifier.fillMaxWidth().heightPx(rowsPx(resume, fields.height))) {
                    if (image != null) SheetSlice(image, resume, fields.height, Modifier.fillMaxSize())
                    SheetOverlays(fields, SheetFields.Part.BOTTOM, headed, edit, s)
                }
                }
                if (image != null && image.height > fields.height.roundToInt()) {
                    val end = image.height.toDouble()
                    SheetSlice(image, fields.height, end, Modifier.fillMaxWidth().heightPx(rowsPx(fields.height, end)).semantics { contentDescription = "ATTACHED FAX" })
                }
            }
            SheetMarks(edit.board, frame, fit.dots, edit.enabled, Modifier.matchParentSize())
            }
        }
    }
}

/**
 * The rows [from] to [to] of a drawn sheet, scaled to the space given and smoothed.
 */
@Composable
private fun SheetSlice(image: ImageBitmap, from: Double, to: Double, modifier: Modifier) {
    val a = from.roundToInt().coerceIn(0, image.height)
    val b = to.roundToInt().coerceIn(a, image.height)
    Canvas(modifier) {
        if (b > a) {
            drawImage(
                image,
                srcOffset = IntOffset(0, a),
                srcSize = IntSize(image.width, b - a),
                dstSize = IntSize(size.width.roundToInt(), size.height.roundToInt()),
                filterQuality = FilterQuality.Low,
            )
        }
    }
}

/** The row of dots at [y] of a drawn sheet. */
private fun sheetRow(image: ImageBitmap, y: Double): ImageBitmap =
    Bitmap.createBitmap(image.asAndroidBitmap(), 0, y.roundToInt().coerceIn(0, image.height - 1), image.width, 1).asImageBitmap()

/**
 * The fields laid over one part of a drawn form: the RE line, typed in
 * place; the check boxes; and each place the recipient prints, which opens TO.
 */
@Composable
private fun SheetOverlays(fields: SheetFields, part: SheetFields.Part, headed: Boolean, edit: SheetEdit, s: Float) {
    val density = LocalDensity.current
    fun Modifier.at(box: SheetFields.Box, y: Double, minHeight: Double = 0.0): Modifier = with(density) {
        offset { IntOffset((box.x * s).roundToInt(), (y * s).roundToInt()) }
            .size((box.w * s).toFloat().toDp(), (maxOf(box.h, minHeight) * s).toFloat().toDp())
    }
    for (box in fields.to) {
        val (p, y) = fields.place(box)
        if (p != part) continue
        Box(Modifier.at(box, y).clickable(enabled = edit.enabled, role = Role.Button, onClickLabel = "CHOOSE", onClick = edit.onTo).semantics { contentDescription = "TO" })
    }
    for (check in fields.checks) {
        val (p, y) = fields.place(check.box)
        if (p != part) continue
        val on = check.name in edit.checks
        Box(
            Modifier.at(check.box, y)
                .clickable(enabled = edit.enabled, role = Role.Checkbox) { edit.onChecks(if (on) edit.checks - check.name else edit.checks + check.name) }
                .semantics { contentDescription = check.label + if (on) ", TICKED" else "" },
        )
    }
    val re = fields.re
    if (re != null && !headed) {
        val (p, y) = fields.place(re.box)
        if (p == part) {
            InlineField(edit.re, edit.onRe, re.style, s, hint = "", label = "RE", singleLine = true, enabled = edit.enabled, modifier = Modifier.at(re.box, y, re.style.line))
        }
    }
}

/** A slot's text style on screen, [s] pixels to the dot, in the faces the renderer prints with. */
@OptIn(ExperimentalTextApi::class)
@Composable
private fun SheetFields.TextStyle.compose(s: Float): TextStyle {
    val w = weight.coerceIn(100, if (mono) 700 else 1000)
    val family = remember(mono, w, pixel) {
        // Integer Roboto Flex: the drawing for a size is picked by `opsz` set to that
        // size in dots, whatever the pixels on screen; Bold is `wght` 700.
        pixel?.let {
            return@remember FontFamily(
                Font(
                    R.font.integer_roboto_flex,
                    FontWeight(w),
                    variationSettings = FontVariation.Settings(FontVariation.Setting("opsz", it.toFloat()), FontVariation.weight(w)),
                ),
            )
        }
        FontFamily(
            Font(
                if (mono) R.font.roboto_mono else R.font.roboto_flex,
                FontWeight(w),
                variationSettings = FontVariation.Settings(FontVariation.weight(w)),
            ),
        )
    }
    return with(LocalDensity.current) {
        TextStyle(
            color = if (white) Color.White else Color.Black,
            fontFamily = family,
            fontWeight = FontWeight(w),
            fontSize = (size * s).toFloat().toSp(),
            lineHeight = (line * s).toFloat().toSp(),
            textAlign = when (align) {
                "center" -> TextAlign.Center
                "right" -> TextAlign.End
                else -> TextAlign.Start
            },
            platformStyle = PlatformTextStyle(includeFontPadding = false),
            lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None),
        )
    }
}

/** Shows a field's text in capitals, letter for letter, as the form prints it. */
private val Capitals = VisualTransformation { text ->
    TransformedText(AnnotatedString(String(CharArray(text.length) { text[it].uppercaseChar() })), OffsetMapping.Identity)
}

/**
 * A field typed on the sheet itself, set as the sheet prints it. It has no
 * box of its own: the form under it is the box. Focused, it scrolls itself
 * clear of the keyboard, as any text field in a scrolling column does.
 */
@Composable
private fun InlineField(
    value: String,
    onChange: (String) -> Unit,
    style: SheetFields.TextStyle,
    s: Float,
    hint: String,
    label: String,
    singleLine: Boolean,
    enabled: Boolean,
    modifier: Modifier,
) {
    val text = style.compose(s)
    val minHeight = with(LocalDensity.current) { (style.line * s).toFloat().toDp() }
    BasicTextField(
        value = value,
        onValueChange = onChange,
        enabled = enabled,
        textStyle = text,
        singleLine = singleLine,
        keyboardOptions = KeyboardOptions(capitalization = if (style.upper) KeyboardCapitalization.Characters else KeyboardCapitalization.Sentences),
        visualTransformation = if (style.upper) Capitals else VisualTransformation.None,
        cursorBrush = SolidColor(text.color),
        modifier = modifier.heightIn(min = minHeight).semantics { contentDescription = label },
        decorationBox = { inner ->
            Box(contentAlignment = Alignment.CenterStart) {
                if (value.isEmpty() && hint.isNotEmpty()) Text(hint, style = text.copy(color = Color.Black.copy(alpha = 0.3f)), modifier = Modifier.fillMaxWidth())
                inner()
            }
        },
    )
}

/**
 * An attached photo where it prints: under the message, the sheet's full width,
 * cropped, dithered at [dots] by its chosen method, each dot sharp. A tap opens
 * it large; a long press opens its menu, which crops or removes it. A photo just added
 * scrolls into view.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SheetPhoto(photo: AttachedPhoto, index: Int, fit: DotFit, edit: SheetEdit, reveal: Boolean, modifier: Modifier = Modifier) {
    val dots = fit.dots
    var menu by remember { mutableStateOf(false) }
    val dithered by produceState<ImageBitmap?>(null, photo.image, photo.dither, dots) {
        value = edit.dithers.get(photo.image, photo.dither, dots)
    }
    val requester = remember { BringIntoViewRequester() }
    LaunchedEffect(edit.appended, reveal) {
        if (reveal && edit.appended > 0) {
            delay(100)
            requester.bringIntoView()
        }
    }
    // Dithered, it is its rows x the sheet's pixels per dot tall; until then, the photo's shape.
    val shown = dithered
    val sized = if (shown != null) modifier.fillMaxWidth().heightPx(fit.px(shown.height))
    else modifier.fillMaxWidth().aspectRatio(photo.image.width.toFloat() / maxOf(1, photo.image.height))
    Box(
        sized
            .bringIntoViewRequester(requester)
            .combinedClickable(enabled = edit.enabled, onClick = { edit.onPhoto(index) }, onLongClick = { menu = true })
            .semantics { contentDescription = "PHOTO ${index + 1}, ${photo.dither.method.label}" },
    ) {
        val bitmap = dithered
        if (bitmap != null) {
            Image(bitmap, contentDescription = null, contentScale = ContentScale.FillBounds, filterQuality = FilterQuality.Low, modifier = Modifier.fillMaxSize())
        } else {
            CircularProgressIndicator(Modifier.size(24.dp).align(Alignment.Center), color = Color.Black, strokeWidth = 2.dp)
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            MenuItem("CROP", R.drawable.ic_menu_crop, {
                menu = false
                edit.onCropPhoto(index)
            })
            MenuItem("REMOVE", R.drawable.ic_menu_delete, {
                menu = false
                edit.onRemovePhoto(index)
            }, destructive = true)
        }
    }
}
