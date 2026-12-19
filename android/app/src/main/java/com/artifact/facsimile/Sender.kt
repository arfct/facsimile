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
 * `send_test` debug hook use this.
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
        if (config == null || !config.isRegistered) throw Failure("MACHINE NOT REGISTERED")
        val numbers = to.map { it.trim() }.filter { it.isNotEmpty() }
        if (numbers.isEmpty()) throw Failure("NO FAX NO.")
        val client = ApiClient(config.server, config.token)
        val jpegs = mutableListOf<ByteArray>()
        val photoIds = images.map { image ->
            val jpeg = ImageScaler.jpeg(image) ?: throw Failure("PHOTO OVER 2 MB")
            jpegs.add(jpeg)
            val id = Machine.newId()
            client.uploadPhoto(id, jpeg)
            logInfo(Tag.SHARE, "Uploaded photo $id, ${jpeg.size} bytes")
            id
        }
        val html = Payload.html(form, re, message, photoIds.indices.map { dithers.getOrNull(it) ?: Dither.Choice() }, checks)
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

    fun jpeg(image: Bitmap): ByteArray? {
        val small = scaled(image)
        for (quality in listOf(85, 70, 55, 40, 25)) {
            val out = ByteArrayOutputStream()
            small.compress(Bitmap.CompressFormat.JPEG, quality, out)
            if (out.size() <= MAX_BYTES) return out.toByteArray()
        }
        return null
    }

    /** Decodes a shared image, already no wider than twice what is sent. */
    fun load(context: Context, uri: Uri): Bitmap? = runCatching {
        val source = ImageDecoder.createSource(context.contentResolver, uri)
        ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val w = info.size.width
            if (w > MAX_WIDTH * 2) {
                val (tw, th) = targetSize(w, info.size.height, MAX_WIDTH * 2)
                decoder.setTargetSize(tw, th)
            }
        }
    }.onFailure { logError(Tag.SHARE, "Could not read shared image: ${it.message}") }.getOrNull()
}
