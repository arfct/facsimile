package com.artifact.facsimile

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.Instant

/**
 * How far one recipient's copy of a sent fax got (docs/plans/2026-12-13-sent-faxes.md, "Status";
 * docs/plans/2026-12-29-fax-states.md for the words and their order).
 */
enum class DeliveryStatus(val label: String, val isFinal: Boolean) {
    /** The send response said no machine has claimed the address. */
    UNCLAIMED("ERROR: UNCLAIMED", true),
    /** Held for the recipient's machines, not yet handed out. */
    WAITING("WAITING FOR RECEIVER", false),
    /** Handed to a machine, not yet confirmed: the server still holds it, so it reads as WAITING does. */
    SENDING("WAITING FOR RECEIVER", false),
    /** DELIVERED: a machine of the recipient's has it, whichever. Stored as `ok`, as before; the receipts may move it on. */
    OK("DELIVERED", true),
    /** SEEN: the sheet was on screen in a recipient's app. The last step. */
    VIEWED("SEEN", true),
    /** A receipt printer printed it. */
    PRINTED("PRINTED", true),
    /** Expired after 99 hours at a machine. */
    FAIL("ERROR: NOT DELIVERED", true),
    /** Gone from the server with no known outcome. */
    ENDED("ERROR: OUTCOME UNKNOWN", true),
    ;

    /** Delivered and not yet seen: the receipts may say more. */
    val awaitsReceipt: Boolean get() = this == OK || this == PRINTED

    /** The order of the steps after the send; a receipt never moves a recipient back. */
    val step: Int get() = when (this) { OK -> 1; PRINTED -> 2; VIEWED -> 3; else -> 0 }

    companion object {
        fun parse(s: String?): DeliveryStatus = entries.firstOrNull { it.name.equals(s, ignoreCase = true) } ?: WAITING
    }
}

/** One recipient of a sent fax: the address as sent (number, email address or `~HANDLE`) and the name picked. */
data class SentRecipient(
    val to: String,
    val name: String?,
    val status: DeliveryStatus,
    /** When it was first viewed and printed, from the receipts (milliseconds). */
    val viewedAt: Long? = null,
    val printedAt: Long? = null,
) {
    /** The time the line gives after its status: PRINTED and SEEN have one. */
    val statusTime: Long?
        get() = when (status) {
            DeliveryStatus.VIEWED -> viewedAt
            DeliveryStatus.PRINTED -> printedAt
            else -> null
        }

    /** What the roll prints after TO: the name, if any, then the address. */
    val display: String get() = display(name, to)

    fun toJson(): JSONObject = JSONObject().apply {
        put("to", to)
        name?.let { put("name", it) }
        put("status", status.name.lowercase())
        viewedAt?.let { put("viewedAt", it) }
        printedAt?.let { put("printedAt", it) }
    }

    companion object {
        /** `DAN +1 415 555 0188`: the name, if any, then the address. */
        fun display(name: String?, to: String): String {
            val address = if (to.startsWith("~")) to else PhoneNumber.display(to)
            return listOf(name.orEmpty().trim().uppercase(), address.uppercase()).filter { it.isNotEmpty() }.distinct().joinToString(" ")
        }

        fun fromJson(o: JSONObject): SentRecipient? {
            val to = o.optStringOrNull("to") ?: return null
            return SentRecipient(
                to, o.optStringOrNull("name"), DeliveryStatus.parse(o.optStringOrNull("status")),
                viewedAt = if (o.has("viewedAt")) o.getLong("viewedAt") else null,
                printedAt = if (o.has("printedAt")) o.getLong("printedAt") else null,
            )
        }
    }
}

/** A fax this phone sent. Its HTML and JPEGs lie beside this record, and the rendered PNG once drawn. */
data class SentFax(
    /** The fax ID the phone made and posted. */
    val id: String,
    val ref: String,
    val sentAt: Long,
    /** This machine, as the header prints it: the number masked. */
    val from: Party,
    val photos: Int,
    val recipients: List<SentRecipient>,
    /** Size of the rendered PNG; null until drawn. */
    val width: Int? = null,
    val height: Int? = null,
    val checkedAt: Long? = null,
    /** Sent only to this account's own addresses: drawn as it prints, with no header. */
    val isSelf: Boolean = false,
    /** The photos' MIME types, in order. A forward keeps those it was received with; one not named is a JPEG. */
    val photoTypes: List<String> = emptyList(),
) {
    fun photoType(index: Int): String = photoTypes.getOrNull(index) ?: "image/jpeg"

    val isRendered: Boolean get() = width != null && height != null
    /** Nothing more to learn: every recipient final and none delivered but not yet seen. */
    val isSettled: Boolean get() = recipients.all { it.status.isFinal && !it.status.awaitsReceipt }
    /** Every transmission is done: only the receipts can say more. */
    val isDelivered: Boolean get() = recipients.all { it.status.isFinal }

    /** Rows of the sheet in dots, when drawn [dots] wide. */
    fun rows(dots: Int = 384): Float = if (width == null || height == null) 0f else height.toFloat() * dots / maxOf(width, 1)

    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("ref", ref)
        put("sentAt", sentAt)
        put("from", from.toJson())
        put("photos", photos)
        put("recipients", JSONArray().apply { recipients.forEach { put(it.toJson()) } })
        width?.let { put("width", it) }
        height?.let { put("height", it) }
        checkedAt?.let { put("checkedAt", it) }
        if (isSelf) put("self", true)
        if (photoTypes.isNotEmpty()) put("photoTypes", JSONArray(photoTypes))
    }

    companion object {
        fun fromJson(o: JSONObject): SentFax? = runCatching {
            val list = o.optJSONArray("recipients") ?: JSONArray()
            SentFax(
                id = o.getString("id"),
                ref = o.optString("ref"),
                sentAt = o.getLong("sentAt"),
                from = Party.fromJson(o.optJSONObject("from")) ?: Party(null, null),
                photos = o.optInt("photos", 0),
                recipients = (0 until list.length()).mapNotNull { SentRecipient.fromJson(list.getJSONObject(it)) },
                width = if (o.has("width")) o.getInt("width") else null,
                height = if (o.has("height")) o.getInt("height") else null,
                checkedAt = if (o.has("checkedAt")) o.getLong("checkedAt") else null,
                isSelf = o.optBoolean("self", false),
                photoTypes = o.optJSONArray("photoTypes")?.let { a -> List(a.length()) { a.getString(it) } }.orEmpty(),
            )
        }.getOrNull()
    }
}

/** Turns the server's answers into statuses. Pure, for the tests. */
object SentStatus {
    /** The server holds a fax 99 hours (`HOLD_MS` in server/src/store.ts). */
    const val HOLD_MS = 99L * 3600 * 1000
    /** The expiry cron runs every 15 minutes; an hour of slack. */
    const val SLACK_MS = 3600L * 1000

    /** Statuses from the send response's `recipients`, by `to`; one it does not name is WAITING. */
    fun initial(addresses: List<String>, names: List<String?>, response: List<ApiClient.RecipientResult>): List<SentRecipient> =
        addresses.mapIndexed { i, to ->
            val match = response.firstOrNull { it.to.equals(to, ignoreCase = true) }
                ?: response.getOrNull(i)?.takeIf { response.size == addresses.size }
            val unclaimed = match != null && (match.status == "404" || match.error == "unclaimed")
            SentRecipient(to, names.getOrNull(i), if (unclaimed) DeliveryStatus.UNCLAIMED else DeliveryStatus.WAITING)
        }

    /** One status from a recipient's transmissions (state, result): delivered once any machine of theirs has it, failed when all have. */
    fun aggregate(transmissions: List<Pair<String, String?>>): DeliveryStatus? {
        if (transmissions.isEmpty()) return null
        if (transmissions.any { it.second == "OK" }) return DeliveryStatus.OK
        if (transmissions.all { it.second == "FAIL" }) return DeliveryStatus.FAIL
        if (transmissions.any { it.first == "sent" }) return DeliveryStatus.SENDING
        return DeliveryStatus.WAITING
    }

    /** The fax with statuses from a report body. Recipients the report does not name keep theirs. */
    fun applying(report: String, fax: SentFax, now: Long = System.currentTimeMillis()): SentFax {
        val list = runCatching { JSONObject(report).getJSONArray("transmissions") }.getOrNull()
            ?: return fax.copy(checkedAt = now)
        val byTo = HashMap<String, MutableList<Pair<String, String?>>>()
        for (i in 0 until list.length()) {
            val t = list.optJSONObject(i) ?: continue
            val to = t.optStringOrNull("to") ?: continue
            byTo.getOrPut(to.uppercase()) { mutableListOf() }.add((t.optStringOrNull("state") ?: "queued") to t.optStringOrNull("result"))
        }
        val recipients = fax.recipients.map { r ->
            // UNCLAIMED stays; so does a recipient the receipts took past DELIVERED.
            if (r.status == DeliveryStatus.UNCLAIMED || r.status.step > 1) r
            else aggregate(byTo[r.to.uppercase()].orEmpty())?.let { r.copy(status = it) } ?: r
        }
        return fax.copy(recipients = recipients, checkedAt = now)
    }

    /**
     * The fax with steps from a `GET /api/v1/faxes/{id}/receipts` body: each recipient goes to the furthest step
     * any of its transmissions reached, with the first time, never back. UNCLAIMED and FAIL stay.
     */
    fun applyingReceipts(receipts: String, fax: SentFax, now: Long = System.currentTimeMillis()): SentFax {
        val list = runCatching { JSONObject(receipts).getJSONArray("receipts") }.getOrNull()
            ?: return fax.copy(checkedAt = now)
        fun time(o: JSONObject, key: String): Long? =
            o.optStringOrNull(key)?.let { runCatching { Instant.parse(it).toEpochMilli() }.getOrNull() }
        val byTo = HashMap<String, MutableList<Pair<Long?, Long?>>>()
        for (i in 0 until list.length()) {
            val r = list.optJSONObject(i) ?: continue
            val to = r.optStringOrNull("to") ?: continue
            if (r.optStringOrNull("delivered") == null) continue
            byTo.getOrPut(to.uppercase()) { mutableListOf() }.add(time(r, "viewed") to time(r, "printed"))
        }
        val recipients = fax.recipients.map { r ->
            val got = byTo[r.to.uppercase()]
            if (r.status == DeliveryStatus.UNCLAIMED || r.status == DeliveryStatus.FAIL || got == null) return@map r
            val printed = got.mapNotNull { it.second }.minOrNull()
            val viewed = got.mapNotNull { it.first }.minOrNull()
            val status = when {
                viewed != null -> DeliveryStatus.VIEWED
                printed != null -> DeliveryStatus.PRINTED
                else -> DeliveryStatus.OK
            }
            if (status.step >= r.status.step) r.copy(status = status, viewedAt = viewed ?: r.viewedAt, printedAt = printed ?: r.printedAt)
            else r
        }
        return fax.copy(recipients = recipients, checkedAt = now)
    }

    /** Whether to ask for the receipts after the report: some recipient is delivered, or the report is gone. */
    fun wantsReceipts(fax: SentFax, reportGone: Boolean): Boolean =
        reportGone || fax.recipients.any { it.status.awaitsReceipt }

    /** The fax after the report said `404`: DELIVERED within the hold (the receipts say if further), ENDED after it. */
    fun applyingGone(fax: SentFax, now: Long = System.currentTimeMillis()): SentFax {
        val expired = now - fax.sentAt >= HOLD_MS
        val next = if (expired) DeliveryStatus.ENDED else DeliveryStatus.OK
        return fax.copy(recipients = fax.recipients.map { if (it.status.isFinal) it else it.copy(status = next) }, checkedAt = now)
    }

    fun worthAsking(fax: SentFax, now: Long = System.currentTimeMillis()): Boolean =
        !fax.isSettled && now - fax.sentAt < HOLD_MS + SLACK_MS

    /** A fax past the hold with a transmission never done: its open recipients ENDED. DELIVERED, PRINTED and SEEN stay. */
    fun expired(fax: SentFax, now: Long = System.currentTimeMillis()): SentFax? {
        if (fax.isDelivered || worthAsking(fax, now)) return null
        return fax.copy(recipients = fax.recipients.map { if (it.status.isFinal) it else it.copy(status = DeliveryStatus.ENDED) })
    }

    /** An address masked as `mask()` in server/src/index.ts masks it. */
    fun mask(address: String): String {
        if (address.contains("@")) {
            val at = address.lastIndexOf('@')
            if (at < 1) return address
            return address.take(1) + "***" + address.substring(at)
        }
        if (!address.startsWith("+") || address.length <= 8) return address
        return address.take(4) + "*".repeat(address.length - 8) + address.takeLast(4)
    }

    /** The transmission the renderer draws for a sent fax, as the server would build it. */
    fun transmission(fax: SentFax, html: String): JSONObject = JSONObject().apply {
        put("id", fax.id)
        put("ref", fax.ref)
        put("from", fax.from.toJson())
        put("date", Instant.ofEpochMilli(fax.sentAt).toString())
        put("html", html)
        put("photos", fax.photos)
        fax.recipients.firstOrNull()?.let { r ->
            val number = if (r.to.startsWith("~")) r.to.uppercase() else mask(r.to)
            put("to", Party(r.name?.uppercase(), number).toJson())
        }
        if (fax.isSelf) put("self", true)
    }
}

/**
 * The sent faxes in the app's storage:
 *
 *     sent/<id>.json      the SentFax record
 *     sent/<id>.html      the HTML as posted
 *     sent/<id>-<n>.jpg   the photos as uploaded, JPEGs unless the record says otherwise
 *     sent/<id>.png       the rendered sheet, once drawn
 */
class SentStore(val root: File) {
    val directory: File get() = File(root, "sent")

    private fun file(id: String, suffix: String) = File(directory, FaxStore.fileSafe(id) + suffix)

    fun htmlFile(fax: SentFax) = file(fax.id, ".html")
    fun imageFile(fax: SentFax) = file(fax.id, ".png")
    fun photoFile(fax: SentFax, index: Int) = file(fax.id, "-$index.jpg")

    /** Saves a sent fax with its HTML and JPEGs, then prunes past [limit]. */
    @Synchronized
    fun save(fax: SentFax, html: String, jpegs: List<ByteArray>, limit: Int = LIMIT): SentFax {
        directory.mkdirs()
        jpegs.forEachIndexed { n, bytes -> writeAtomic(photoFile(fax, n), bytes) }
        writeAtomic(htmlFile(fax), html.toByteArray())
        update(fax)
        prune(limit)
        return fax
    }

    /** Rewrites a sent fax's record (statuses, rendered size). */
    @Synchronized
    fun update(fax: SentFax) {
        directory.mkdirs()
        writeAtomic(file(fax.id, ".json"), fax.toJson().toString(2).toByteArray())
    }

    fun savePng(fax: SentFax, png: ByteArray) {
        directory.mkdirs()
        writeAtomic(imageFile(fax), png)
    }

    /** Every sent fax, oldest first (the roll's order). */
    fun list(): List<SentFax> {
        val files = directory.listFiles { f -> f.name.endsWith(".json") } ?: return emptyList()
        return files.mapNotNull { f -> runCatching { SentFax.fromJson(JSONObject(f.readText())) }.getOrNull() }
            .sortedWith(compareBy<SentFax> { it.sentAt }.thenBy { it.id })
    }

    fun html(fax: SentFax): String? = htmlFile(fax).takeIf { it.exists() }?.readText()

    /** Its rows drawn [dots] wide for a printer, once drawn ([PrintWidth]). */
    fun printRowsFile(fax: SentFax, dots: Int) = file(fax.id, "-print-$dots.rows")

    /** Whether its HTML and every photo are still here: [source] would give them. */
    fun hasSource(fax: SentFax): Boolean =
        htmlFile(fax).exists() && (0 until fax.photos).all { photoFile(fax, it).exists() }

    /** What it was drawn from, for drawing it again at a printer's width; null when its HTML is gone. */
    fun source(fax: SentFax): FaxSource? {
        val html = html(fax) ?: return null
        val photos = (0 until fax.photos).map { n ->
            val f = photoFile(fax, n)
            if (!f.exists()) return null
            FaxSource.Photo(f.readBytes(), fax.photoType(n))
        }
        return FaxSource(SentStatus.transmission(fax, html), photos)
    }

    /** Its record, HTML, JPEGs, PNG and the drawings kept at printers' widths. */
    fun remove(fax: SentFax) {
        file(fax.id, ".json").delete()
        htmlFile(fax).delete()
        imageFile(fax).delete()
        (0 until fax.photos).forEach { photoFile(fax, it).delete() }
        val prefix = FaxStore.fileSafe(fax.id) + "-print-"
        directory.listFiles { f -> f.name.startsWith(prefix) }?.forEach { it.delete() }
    }

    /** Deletes all but the newest [limit] sent faxes. */
    @Synchronized
    fun prune(limit: Int = LIMIT) {
        val all = list()
        if (all.size <= limit) return
        all.take(all.size - limit).forEach { remove(it) }
        logInfo(Tag.STORE, "Pruned ${all.size - limit} sent faxes")
    }

    fun removeAll() {
        directory.deleteRecursively()
    }

    private fun writeAtomic(file: File, bytes: ByteArray) {
        val tmp = File(file.parentFile, ".${file.name}.tmp")
        tmp.writeBytes(bytes)
        if (!tmp.renameTo(file)) {
            file.delete()
            tmp.renameTo(file)
        }
    }

    companion object {
        /** The newest sent faxes kept. */
        const val LIMIT = 100
    }
}
