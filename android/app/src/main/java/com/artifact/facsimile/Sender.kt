package com.artifact.facsimile

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Paint
import android.net.Uri
import java.io.ByteArrayOutputStream
import kotlin.math.roundToInt

/**
 * Sends a fax: scales and uploads the photos, then posts the HTML. The
 * compose sheet (from the FAX button and the share target) and the
 * `send_test` debug hook use this. [sendAgain] sends a kept fax as it is.
 */
class Sender(private val config: MachineConfig?, private val keep: SentStore? = null) {
    class Failure(message: String) : Exception(message)

    /**
     * [names] are the names picked for [to], in order, for the SENT copy.
     * [dithers] are how each of [images] is dithered, in order; a photo
     * without one gets the default (DBS, no options). [machines] limits a
     * self send to those machines of the account. [checks] are the form's
     * check boxes ticked.
     */
    suspend fun send(
        to: List<String>,
        form: FaxForm,
        re: String?,
        message: String?,
        images: List<Bitmap>,
        names: List<String?> = emptyList(),
        dithers: List<Dither.Choice> = emptyList(),
        machines: List<String>? = null,
        checks: Set<String> = emptySet(),
    ): ApiClient.Sent {
        val jpegs = images.map { ImageScaler.jpeg(it) ?: throw Failure("PHOTO OVER 2 MB") }
        val html = Payload.html(form, re, message, jpegs.indices.map { dithers.getOrNull(it) ?: Dither.Choice() }, checks)
        return post(to, names, html, jpegs, machines)
    }

    /**
     * SEND AGAIN with no cover (docs/plans/2026-12-29-forward-and-resend.md, decision 2): the
     * kept HTML and JPEGs as they are, as a new fax with nothing to say it is a repeat.
     */
    suspend fun sendAgain(
        attached: AttachedFax,
        to: List<String>,
        names: List<String?> = emptyList(),
        machines: List<String>? = null,
    ): ApiClient.Sent = post(to, names, attached.html, attached.photos, machines)

    /** Uploads [jpegs] under new IDs, posts [html] under a new fax ID and keeps the SENT copy. */
    private suspend fun post(to: List<String>, names: List<String?>, html: String, jpegs: List<ByteArray>, machines: List<String>?): ApiClient.Sent {
        if (config == null || !config.isRegistered) throw Failure("MACHINE NOT REGISTERED")
        val numbers = to.map { it.trim() }.filter { it.isNotEmpty() }
        if (numbers.isEmpty()) throw Failure("NO FAX NO.")
        val client = ApiClient(config.server, config.token)
        val photoIds = jpegs.map { jpeg ->
            val id = Machine.newId()
            client.uploadPhoto(id, jpeg)
            logInfo(Tag.SHARE, "Uploaded photo $id, ${jpeg.size} bytes")
            id
        }
        val faxId = Machine.newId()
        val sent = client.sendFax(faxId, numbers, html, photoIds, machines)
        logInfo(Tag.SHARE, "Sent fax $faxId ref ${sent.ref} to ${numbers.size} numbers, ${sent.transmissions} transmissions")
        keep(faxId, sent, numbers, names, html, jpegs)
        return sent
    }

    /** Writes the SENT copy (docs/plans/2026-12-13-sent-faxes.md). A failure here is logged; the fax is sent. */
    private fun keep(id: String, sent: ApiClient.Sent, to: List<String>, names: List<String?>, html: String, jpegs: List<ByteArray>) {
        val store = keep ?: return
        val config = config ?: return
        val fax = SentFax(
            id = id,
            ref = sent.ref,
            sentAt = System.currentTimeMillis(),
            from = config.fromParty(),
            photos = jpegs.size,
            recipients = SentStatus.initial(to, names, sent.recipients),
            isSelf = to.all(config::isOwn),
        )
        try {
            store.save(fax, html, jpegs)
            logInfo(Tag.SHARE, "Kept fax $id for SENT")
        } catch (e: Exception) {
            logError(Tag.SHARE, "Could not keep fax $id: ${e.message}")
        }
    }
}

/** Scales a photo to 576 pixels wide at most and encodes it as a JPEG under 2 MB. */
object ImageScaler {
    const val MAX_WIDTH = 576
    const val MAX_BYTES = 2_000_000

    /**
     * The widest a photo is decoded: 576 × 3, so a crop zoomed in 3 times
     * still has 576 pixels for 576 dots (docs/plans/2026-12-19-photo-crop.md).
     */
    const val MAX_SOURCE_WIDTH = MAX_WIDTH * PhotoCrop.MAX_ZOOM.toInt()

    fun targetSize(width: Int, height: Int, maxWidth: Int = MAX_WIDTH): Pair<Int, Int> {
        val w = minOf(maxWidth, width).coerceAtLeast(1)
        val h = maxOf(1, (height.toDouble() * w / maxOf(width, 1)).roundToInt())
        return w to h
    }

    fun scaled(image: Bitmap): Bitmap {
        val (w, h) = targetSize(image.width, image.height)
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        canvas.drawColor(Color.WHITE)
        val src = if (image.config == Bitmap.Config.HARDWARE) image.copy(Bitmap.Config.ARGB_8888, false) else image
        canvas.drawBitmap(src, null, android.graphics.Rect(0, 0, w, h), Paint(Paint.FILTER_BITMAP_FLAG))
        return out
    }

    /**
     * [crop] cut from [source] and scaled to 576 pixels wide at most: the
     * photo as it is sent, printed and previewed.
     */
    fun cropped(source: Bitmap, crop: PhotoCrop): Bitmap {
        val r = crop.pixels(source.width, source.height)
        val (w, h) = targetSize(r.width, r.height)
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        canvas.drawColor(Color.WHITE)
        val src = if (source.config == Bitmap.Config.HARDWARE) source.copy(Bitmap.Config.ARGB_8888, false) else source
        canvas.drawBitmap(src, android.graphics.Rect(r.left, r.top, r.right, r.bottom), android.graphics.Rect(0, 0, w, h), Paint(Paint.FILTER_BITMAP_FLAG))
        return out
    }

    fun jpeg(image: Bitmap): ByteArray? {
        val small = scaled(image)
        for (quality in listOf(85, 70, 55, 40, 25)) {
            val out = ByteArrayOutputStream()
            small.compress(Bitmap.CompressFormat.JPEG, quality, out)
            if (out.size() <= MAX_BYTES) return out.toByteArray()
        }
        return null
    }

    /** Decodes a shared or picked image, no wider than [MAX_SOURCE_WIDTH]: the source a crop is cut from. */
    fun load(context: Context, uri: Uri): Bitmap? = runCatching {
        val source = ImageDecoder.createSource(context.contentResolver, uri)
        ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val w = info.size.width
            if (w > MAX_SOURCE_WIDTH) {
                val (tw, th) = targetSize(w, info.size.height, MAX_SOURCE_WIDTH)
                decoder.setTargetSize(tw, th)
            }
        }
    }.onFailure { logError(Tag.SHARE, "Could not read shared image: ${it.message}") }.getOrNull()
}
