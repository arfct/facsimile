package com.artifact.facsimile

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.Instant

/**
 * What a cover preview is drawn from: the FAX sheet's fields and this
 * machine, as the server would put them in the transmission. The same as
 * `CoverInput` in ios/ShareUI/CoverPreview.swift.
 */
data class CoverInput(
    val toName: String?,
    val toNumber: String?,
    val fromName: String?,
    val fromNumber: String?,
    val fromHandle: String?,
    val re: String,
    val message: String,
    val photoCount: Int,
    /** The photos attached, by identity, so a photo swapped for another redraws. */
    val photoIds: List<Int> = emptyList(),
    /** Each photo's dithering, so the cover preview prints it as the fax will. */
    val dithers: List<Dither.Choice> = emptyList(),
) {
    /** The transmission `render()` takes. The ref is empty: the server gives one only when the fax is sent. */
    fun transmission(form: FaxForm, date: Instant): JSONObject = JSONObject().apply {
        put("id", "preview")
        put("ref", "")
        put("from", party(fromName, fromNumber, fromHandle))
        put("to", party(toName, toNumber, null))
        put("date", date.toString())
        put("html", Payload.html(form, re, message, List(photoCount) { dithers.getOrElse(it) { Dither.Choice() } }))
        put("photos", photoCount)
    }

    private fun party(name: String?, number: String?, handle: String?) = JSONObject().apply {
        name?.let { put("name", it) }
        number?.let { put("number", it) }
        handle?.let { put("handle", it) }
    }

    companion object {
        fun of(recipient: Recipient?, config: MachineConfig?, re: String, message: String, photos: List<AttachedPhoto>) = CoverInput(
            toName = recipient?.name?.uppercase(),
            toNumber = recipient?.let { if (it.handle != null) it.number.uppercase() else SentStatus.mask(it.number) },
            fromName = config?.name?.uppercase(),
            // The account's default when it is known (linked numbers), else the number claimed.
            fromNumber = config?.fromNumber?.let { SentStatus.mask(it) },
            fromHandle = config?.fromHandle,
            re = re,
            message = message,
            photoCount = photos.size,
            photoIds = photos.map { System.identityHashCode(it.image) },
            dithers = photos.map { it.dither },
        )
    }
}

/**
 * The cover previews of one FAX sheet. Only the forms asked for (the page
 * shown and its neighbours) are drawn, one at a time, the page shown first,
 * with [FaxRenderer] and the bundled renderer page; the rest are dropped.
 */
class CoverPreviews(private val context: Context, private val scope: CoroutineScope) {
    /** The sheet for each drawn form, 1-bit, one pixel per dot. */
    val sheets = mutableStateMapOf<FaxForm, ImageBitmap>()
    val failed = mutableStateMapOf<FaxForm, Boolean>()

    private val drawnFrom = mutableMapOf<FaxForm, CoverInput>()
    private var input: CoverInput? = null
    private var wanted: List<FaxForm> = emptyList()
    private var running = false
    /** The attached photos as the renderer takes them (JPEG data URLs, scaled as sent), kept with the bitmap. */
    private var encoded: List<Pair<Bitmap, String?>> = emptyList()
    private var attached: List<Bitmap> = emptyList()
    private val date = Instant.now()

    /** Asks for [current] and its neighbours to be drawn from [input], with the [photos] attached. */
    fun show(current: FaxForm, input: CoverInput, photos: List<Bitmap>) {
        attached = photos
        val all = FaxForm.entries
        val i = current.ordinal
        val order = mutableListOf(current)
        for (d in 1..REACH) {
            if (i + d < all.size) order += all[i + d]
            if (i - d >= 0) order += all[i - d]
        }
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
            val done = encoded
            encoded = withContext(Dispatchers.Default) {
                attached.map { image ->
                    done.firstOrNull { it.first === image }
                        ?: (image to ImageScaler.jpeg(image)?.let { FaxRenderer.dataUrl(it, "image/jpeg") })
                }
            }
            val photos = encoded.mapNotNull { it.second }
            val result = FaxRenderer.render(context, input.transmission(form, date), photos, DOTS)
            drawnFrom[form] = input
            failed.remove(form)
            if (form !in wanted) return
            val bitmap = withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(result.png, 0, result.png.size) }
            if (bitmap != null) sheets[form] = bitmap.asImageBitmap()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.SHARE, "Preview of ${form.raw} failed: ${e.message}")
            drawnFrom[form] = input
            failed[form] = true
        }
    }

    companion object {
        const val DOTS = 384

        /** How many pages either side of the one shown are drawn ahead. */
        const val REACH = 1
    }
}

private val SHEET_HEIGHT = 420.dp

/**
 * The FORM pager: one page per cover sheet, swiped sideways; the page shown
 * is the form sent. Each page is the sheet as it will print, drawn at 384
 * dots and scaled to the page's width without smoothing, scrolled down for a
 * tall sheet, with the form's name under it. As iOS's `CoverPager`.
 */
@Composable
fun CoverPager(form: FaxForm, onForm: (FaxForm) -> Unit, input: CoverInput, photos: List<Bitmap>) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val previews = remember { CoverPreviews(context.applicationContext, scope) }
    val pager = rememberPagerState(initialPage = form.ordinal) { FaxForm.entries.size }
    val latestInput by rememberUpdatedState(input)
    val latestPhotos by rememberUpdatedState(photos)
    var started by remember { mutableStateOf(false) }

    // The page shown is the form; a page change draws it (and its neighbours) at once.
    LaunchedEffect(pager) {
        snapshotFlow { pager.currentPage }.collect { page ->
            val f = FaxForm.entries[page]
            onForm(f)
            previews.show(f, latestInput, latestPhotos)
            started = true
        }
    }
    // Typing redraws after a pause.
    LaunchedEffect(input) {
        if (started) delay(400)
        previews.show(FaxForm.entries[pager.currentPage], input, latestPhotos)
    }
    // A tap on a dot.
    LaunchedEffect(form) {
        if (pager.currentPage != form.ordinal && !pager.isScrollInProgress) pager.animateScrollToPage(form.ordinal)
    }
    if (BuildConfig.DEBUG) {
        LaunchedEffect(Unit) {
            val fraction = DebugHooks.Compose.swipe ?: return@LaunchedEffect
            delay(2_500)
            pager.scrollToPage(pager.currentPage, fraction.coerceIn(-0.5f, 0.5f))
        }
    }

    Column(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        HorizontalPager(state = pager, beyondViewportPageCount = 0, modifier = Modifier.fillMaxWidth()) { page ->
            val f = FaxForm.entries[page]
            Column(
                Modifier.fillMaxWidth().semantics { contentDescription = "FORM ${f.label}" },
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Box(
                    Modifier.padding(horizontal = 24.dp).fillMaxWidth().height(SHEET_HEIGHT)
                        .background(Color.White)
                        .border(0.5.dp, Color.Black.copy(alpha = 0.15f))
                        .verticalScroll(rememberScrollState()),
                ) {
                    val sheet = previews.sheets[f]
                    when {
                        sheet != null -> Image(
                            sheet,
                            contentDescription = null,
                            contentScale = ContentScale.FillWidth,
                            filterQuality = FilterQuality.None,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        previews.failed[f] == true -> Box(Modifier.fillMaxWidth().height(SHEET_HEIGHT), contentAlignment = Alignment.Center) {
                            Text("NO PREVIEW", color = Color.Black, style = MaterialTheme.typography.bodySmall)
                        }
                        else -> Box(Modifier.fillMaxWidth().height(SHEET_HEIGHT), contentAlignment = Alignment.Center) {
                            CircularProgressIndicator(Modifier.size(24.dp), color = Color.Black, strokeWidth = 2.dp)
                        }
                    }
                }
                Text(
                    f.label,
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    modifier = Modifier.padding(top = 8.dp),
                )
            }
        }
        Row(
            Modifier.padding(top = 10.dp).semantics {
                contentDescription = "PAGE ${form.ordinal + 1} OF ${FaxForm.entries.size}"
            },
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            for (f in FaxForm.entries) {
                Box(
                    Modifier.size(7.dp).background(
                        if (f == form) MaterialTheme.colorScheme.onBackground else MaterialTheme.colorScheme.onBackground.copy(alpha = 0.3f),
                        CircleShape,
                    ).clickable { onForm(f) },
                )
            }
        }
    }
}
