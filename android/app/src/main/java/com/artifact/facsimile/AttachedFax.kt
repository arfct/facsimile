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
import java.time.Instant
import java.time.ZoneId

/** What a send posts: the HTML and its photos, `photo:0` first, each with its own type. */
class Outgoing(val html: String, val photos: List<FaxSource.Photo>) {
    companion object {
        /**
         * The sheet typed, with its photos already scaled to [jpegs] and its marks drawn as
         * [layer], a PNG that goes last. Null when there is nothing on it, which over an attached
         * fax is no cover: no form, no words, no photos and no marks.
         */
        fun of(form: FaxForm, re: String?, message: String?, jpegs: List<ByteArray>, dithers: List<Dither.Choice>, checks: Set<String>, layer: ByteArray? = null): Outgoing? {
            if (form == FaxForm.NONE && re.isNullOrBlank() && message.isNullOrBlank() && jpegs.isEmpty() && layer == null) return null
            return sheet(form, re, message, jpegs, dithers, checks, layer)
        }

        /** The same with nothing on it too: a fax of its own may be blank. */
        fun sheet(form: FaxForm, re: String?, message: String?, jpegs: List<ByteArray>, dithers: List<Dither.Choice>, checks: Set<String>, layer: ByteArray? = null): Outgoing {
            val html = Payload.html(form, re, message, jpegs.indices.map { dithers.getOrNull(it) ?: Dither.Choice() }, checks, layer != null)
            return Outgoing(html, jpegs.map { FaxSource.Photo(it, "image/jpeg") } + listOfNotNull(layer?.let { FaxSource.Photo(it, "image/png") }))
        }
    }
}

/**
 * A fax attached to the FAX sheet, locked: its words, form and photos go as they were kept and
 * cannot be edited (docs/plans/2026-12-29-forward-and-resend.md). [kind] is FORWARD for a fax
 * received and SEND AGAIN for one sent. [source] is what the fax was drawn from. [to] is who the
 * sheet opens addressed to; null leaves TO empty.
 */
class AttachedFax(val kind: AttachedPayload.Kind, val source: FaxSource, val to: Recipient?) {
    class Failure(message: String) : Exception(message)

    /** The photos a cover over it may have: what it leaves of the fax's 8, less one for the cover's marks if it is [marked], up to 4. */
    fun photosLeft(marked: Boolean = false): Int = (MAX_PHOTOS - source.photos.size - if (marked) 1 else 0).coerceIn(0, SharedContent.MAX_PHOTOS)

    /** Whether a cover with [photos] photos has a place left for its marks. */
    fun takesMarks(photos: Int): Boolean = source.photos.size + photos < MAX_PHOTOS

    /**
     * What goes out under [cover], or under none. SEND AGAIN with no cover is the kept HTML and
     * photos as they are; anything else is an attached payload ([AttachedPayload]). Throws when
     * the server would refuse it for its size.
     */
    fun outgoing(cover: Outgoing?, zone: ZoneId = ZoneId.systemDefault()): Outgoing {
        if (cover == null && kind == AttachedPayload.Kind.AGAIN) return Outgoing(source.transmission.getString("html"), source.photos)
        val built = build(cover, zone)
        built.tooLarge?.let { throw Failure(it.message) }
        return Outgoing(built.html, built.photos.map { if (it.fromCover) cover!!.photos[it.index] else source.photos[it.index] })
    }

    private fun build(cover: Outgoing?, zone: ZoneId) =
        AttachedPayload.build(kind, source.transmission, source.photos.size, cover?.let { AttachedPayload.Cover(it.html, it.photos.size) }, zone)

    /**
     * What the renderer draws to show it under [cover]'s HTML, or under none, as it will print
     * now. The cover's photos are not in it: the sheet draws those itself. A payload too large to
     * send is still shown.
     */
    fun preview(cover: String?): Outgoing {
        if (cover == null && kind == AttachedPayload.Kind.AGAIN) return outgoing(null)
        val built = build(cover?.let { Outgoing(it, emptyList()) }, ZoneId.systemDefault())
        return Outgoing(built.html, built.photos.map { source.photos[it.index] })
    }

    companion object {
        /** The most photos one fax carries, the attached fax's and the cover's together. */
        const val MAX_PHOTOS = 8

        /** SEND AGAIN: a sent fax to its first recipient. Null when its HTML or a photo is gone. */
        fun again(fax: SentFax, store: SentStore): AttachedFax? {
            val source = runCatching { store.source(fax) }.getOrNull() ?: return null
            return AttachedFax(AttachedPayload.Kind.AGAIN, source, fax.recipients.firstOrNull()?.let { Recipient(it.name, it.to) })
        }

        /** FORWARD: a received fax, to nobody yet. Null when what it was drawn from is not kept. */
        fun forward(fax: SavedFax, store: FaxStore): AttachedFax? =
            store.source(fax.id)?.let { AttachedFax(AttachedPayload.Kind.FORWARD, it, null) }
    }
}

/**
 * The attached fax on the FAX sheet with no cover, drawn whole by the bundled renderer [dots] wide as it will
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
            val (transmission, photos) = withContext(Dispatchers.Default) {
                val out = attached.preview(null)
                input.transmission(out.html, out.photos.size, date, self) to out.photos.map { FaxRenderer.dataUrl(it.data, it.type) }
            }
            val result = FaxRenderer.render(context, transmission, photos, dots)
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
                val fit = DotFit(drawn.width, constraints.maxWidth)
                Image(
                    drawn,
                    contentDescription = null,
                    contentScale = ContentScale.FillBounds,
                    filterQuality = FilterQuality.Low,
                    modifier = Modifier.fillMaxWidth().heightPx(fit.px(drawn.height)).background(Color.White).border(0.5.dp, Color.Black.copy(alpha = 0.15f)),
                )
            }
            // It can still be sent: the receiving machine draws it.
            failed -> Text("NO PREVIEW", color = Color.Gray, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(16.dp))
            else -> CircularProgressIndicator(Modifier.padding(top = 96.dp).size(24.dp).align(Alignment.TopCenter), color = Color.Black, strokeWidth = 2.dp)
        }
    }
}
