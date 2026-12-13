package com.artifact.facsimile

import android.util.Log
import org.json.JSONObject

/** Log tags, read with `adb logcat -s Facsimile.machine Facsimile.render …`. */
object Tag {
    const val MACHINE = "Facsimile.machine"
    const val RENDER = "Facsimile.render"
    const val API = "Facsimile.api"
    const val STORE = "Facsimile.store"
    const val SHARE = "Facsimile.share"
    const val WIDGET = "Facsimile.widget"
    const val DEBUG = "Facsimile.debug"
    const val PRINTER = "Facsimile.printer"
    const val READER = "Facsimile.reader"
}

internal fun logInfo(tag: String, message: String) {
    runCatching { Log.i(tag, message) }.onFailure { println("$tag: $message") }
}

internal fun logError(tag: String, message: String) {
    runCatching { Log.e(tag, message) }.onFailure { println("$tag: $message") }
}

/** A name, a number and a handle, as the server puts them in a transmission. */
data class Party(val name: String?, val number: String?, val handle: String? = null) {
    fun toJson(): JSONObject = JSONObject().apply {
        name?.let { put("name", it) }
        number?.let { put("number", it) }
        handle?.let { put("handle", it) }
    }

    companion object {
        fun fromJson(o: JSONObject?): Party? = o?.let {
            Party(it.optStringOrNull("name"), it.optStringOrNull("number"), DeepLink.handle(it.optStringOrNull("handle")))
        }
    }
}

/** A transmission as `GET /v1/machines/{id}/poll` returns it; [raw] goes to the renderer. */
data class Transmission(
    val id: String,
    val ref: String?,
    val from: Party?,
    val date: String?,
    val photos: Int,
    val raw: JSONObject,
) {
    companion object {
        fun parse(text: String): Transmission? {
            val o = runCatching { JSONObject(text) }.getOrNull() ?: return null
            val id = o.optStringOrNull("id") ?: return null
            if (!o.has("html")) return null
            return Transmission(
                id = id,
                ref = o.optStringOrNull("ref"),
                from = Party.fromJson(o.optJSONObject("from")),
                date = o.optStringOrNull("date"),
                photos = o.optInt("photos", 0),
                raw = o,
            )
        }
    }
}

/** This phone's machine. The token is kept encrypted (see [TokenVault]). */
data class MachineConfig(
    val server: String,
    val name: String,
    val number: String,
    val machineId: String? = null,
    val token: String? = null,
    val width: Int = 384,
    /** The machine's handle, for links to it (`/to/<handle>/<name>`). Older claims have none. */
    val handle: String? = null,
) {
    val isRegistered: Boolean get() = machineId != null && token != null

    /** This config with [learned] as its handle (from a poll), or null when there is nothing to change. */
    fun withHandle(learned: String?): MachineConfig? =
        if (learned == null || learned == handle) null else copy(handle = learned)
}

/** A fax this phone received and rendered. The PNG lies beside this record. */
data class SavedFax(
    val id: String,
    val ref: String?,
    val from: Party?,
    val date: String?,
    val width: Int,
    val height: Int,
    val receivedAt: Long,
    val file: String,
    /** A printer was attached and this fax has not come out of it yet. */
    val unprinted: Boolean = false,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        ref?.let { put("ref", it) }
        from?.let { put("from", it.toJson()) }
        date?.let { put("date", it) }
        put("width", width)
        put("height", height)
        put("receivedAt", receivedAt)
        put("file", file)
        if (unprinted) put("unprinted", true)
    }

    /** Rows of the sheet in dots, when it is drawn [dots] wide. */
    fun rows(dots: Int = 384): Float = height.toFloat() * dots / maxOf(width, 1)

    companion object {
        fun fromJson(o: JSONObject): SavedFax? = runCatching {
            SavedFax(
                id = o.getString("id"),
                ref = o.optStringOrNull("ref"),
                from = Party.fromJson(o.optJSONObject("from")),
                date = o.optStringOrNull("date"),
                width = o.getInt("width"),
                height = o.getInt("height"),
                receivedAt = o.getLong("receivedAt"),
                file = o.getString("file"),
                unprinted = o.optBoolean("unprinted", false),
            )
        }.getOrNull()
    }
}

/** The forms the compose sheet offers. [dataForm] is the `data-form` value. */
enum class FaxForm(val dataForm: String?, val label: String) {
    NONE(null, "NONE"),
    STANDARD("standard", "STANDARD"),
    ADDRESSED("addressed", "ADDRESSED"),
    STAMP("stamp", "STAMP"),
}

/**
 * A recipient: a name shown and an E.164 number, and the number's label in
 * contacts. A saved person's [number] is `~HANDLE`, sent as is.
 */
data class Recipient(val name: String?, val number: String, val label: String? = null) {
    val key: String get() = "$number|${name.orEmpty()}|${label.orEmpty()}"

    /** The handle, when this recipient is a person saved from a link. */
    val handle: String? get() = if (number.startsWith("~")) number.drop(1) else null

    fun toJson(): JSONObject = JSONObject().apply {
        name?.let { put("name", it) }
        put("number", number)
    }

    companion object {
        /** The name of the picker's first row, this machine's own number. */
        const val MYSELF_NAME = "Myself"

        fun fromJson(o: JSONObject): Recipient? {
            val number = o.optStringOrNull("number") ?: return null
            return Recipient(o.optStringOrNull("name"), number)
        }
    }
}

internal fun JSONObject.optStringOrNull(key: String): String? =
    if (has(key) && !isNull(key)) optString(key) else null
