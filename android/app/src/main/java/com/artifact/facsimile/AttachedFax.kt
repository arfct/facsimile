package com.artifact.facsimile

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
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
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.Instant

/**
 * A fax attached to the FAX sheet, locked: its words, form and photos go as they were kept and
 * cannot be edited (docs/plans/2026-12-29-forward-and-resend.md). [source] is what the fax was
 * drawn from, which a received fax keeps too ([FaxStore.source]). [to] is who the sheet opens
 * addressed to; null leaves TO empty.
 */
class AttachedFax(val source: FaxSource, val to: Recipient?) {
    /** The HTML as kept. */
    val html: String get() = source.transmission.getString("html")

    /** The photos' bytes as kept, in the order the HTML numbers them. */
    val photos: List<ByteArray> get() = source.photos.map { it.data }

    /**
     * What the renderer draws to show it as it will print now: from this machine, to the
     * recipient chosen, dated [date]. [self] draws the content alone, as a self send prints.
     */
    fun transmission(input: CoverInput, date: Instant, self: Boolean): JSONObject =
        input.transmission(html, source.photos.size, date).apply { if (self) put("self", true) }

    companion object {
        /** SEND AGAIN: a sent fax to its first recipient. Null when its HTML or a photo is gone. */
        fun again(fax: SentFax, store: SentStore): AttachedFax? {
            val source = runCatching { store.source(fax) }.getOrNull() ?: return null
            return AttachedFax(source, fax.recipients.firstOrNull()?.let { Recipient(it.name, it.to) })
        }
    }
}

/**
 * The attached fax on the FAX sheet, drawn whole by the bundled renderer [dots] wide as it will
 * print now, at a whole number of screen pixels per dot. Nothing on it takes a tap. It is drawn
 * again when the recipient changes.
 */
@Composable
fun AttachedSheet(attached: AttachedFax, input: CoverInput, self: Boolean, dots: Int, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val date = remember { Instant.now() }
    var image by remember { mutableStateOf<ImageBitmap?>(null) }
    var failed by remember { mutableStateOf(false) }
    LaunchedEffect(attached, input, self, dots) {
        image = null
        failed = false
        try {
            val photos = withContext(Dispatchers.Default) { attached.source.dataUrls }
            val result = FaxRenderer.render(context, attached.transmission(input, date, self), photos, dots)
            image = withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(result.png, 0, result.png.size) }?.asImageBitmap()
            failed = image == null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.SHARE, "Preview of the attached fax failed: ${e.message}")
            failed = true
        }
    }
    Box(modifier.fillMaxWidth().semantics { contentDescription = "ATTACHED FAX" }) {
        val drawn = image
        when {
            drawn != null -> BoxWithConstraints(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 12.dp)) {
                val fit = DotScale.fit(constraints.maxWidth, drawn.width)
                Image(
                    drawn,
                    contentDescription = null,
                    contentScale = ContentScale.FillBounds,
                    filterQuality = FilterQuality.None,
                    modifier = Modifier.dotFit(fit, fit.px(drawn.height)).background(Color.White).border(0.5.dp, Color.Black.copy(alpha = 0.15f)),
                )
            }
            // It can still be sent: the receiving machine draws it.
            failed -> Text("NO PREVIEW", color = Color.Gray, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(16.dp))
            else -> CircularProgressIndicator(Modifier.padding(top = 96.dp).size(24.dp).align(Alignment.TopCenter), color = Color.Black, strokeWidth = 2.dp)
        }
    }
}
