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
    const val PUSH = "Facsimile.push"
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
    /** The account's addresses as the server last answered them; null until it has (and in configs saved before linked numbers). */
    val account: Account? = null,
) {
    val isRegistered: Boolean get() = machineId != null && token != null

    /** The address faxes go out from: the account's default, or the number claimed when the account is not known. */
    val fromNumber: String get() = account?.sendFrom ?: number

    /** The handle faxes go out with: the default's, or the machine's when the account is not known. */
    val fromHandle: String? get() = account?.let { a -> a.sender?.handle ?: handle.takeIf { a.sendFrom == number } } ?: handle

    /** The `from` party a fax is headed and kept with: the name, the default address masked, and its handle. */
    fun fromParty(): Party = Party(name.uppercase(), SentStatus.mask(fromNumber), fromHandle)

    /** The account's addresses, or the claimed number alone while the account is not known. */
    val ownNumbers: List<LinkedNumber> get() = account?.numbers ?: listOf(LinkedNumber(number, handle, true))

    /**
     * True when [address] (a number, an email address or `~HANDLE`) is one of this account's own:
     * a fax to it is a self send, which prints the content alone (server/public/render/README.md, "Self sends").
     */
    fun isOwn(address: String): Boolean {
        val a = address.trim()
        if (a.isEmpty()) return false
        if (a.startsWith("~")) {
            val h = a.drop(1)
            return ownNumbers.any { it.handle.equals(h, ignoreCase = true) }
        }
        return ownNumbers.any { it.number.equals(a, ignoreCase = true) }
    }

    companion object {
        /**
         * The config as [MachinePrefs] saved it: [get] reads a saved string, [open] unseals the token.
         * Null when no number was saved. A config saved before linked numbers has no `account`.
         */
        fun restore(get: (String) -> String?, width: Int = 384, open: (String) -> String? = { it }): MachineConfig? {
            val number = get("number") ?: return null
            return MachineConfig(
                server = get("server") ?: Servers.default,
                name = get("name").orEmpty(),
                number = number,
                machineId = get("machineId"),
                token = get("token")?.let(open),
                width = width,
                handle = get("handle"),
                account = Account.parse(get("account")),
            )
        }
    }

    /** This config with [learned] as its handle (from a poll), or null when there is nothing to change. */
    fun withHandle(learned: String?): MachineConfig? =
        if (learned == null || learned == handle) null else copy(handle = learned)
}

/** One address of the account: a fax number (E.164) or an email address, its handle, and whether faxes go out from it. */
data class LinkedNumber(val number: String, val handle: String?, val isDefault: Boolean) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("number", number)
        handle?.let { put("handle", it) }
        put("default", isDefault)
    }
}

/**
 * The person's addresses (docs/plans/2026-12-14-linked-numbers.md, "API"):
 * [sendFrom], the default, and [numbers] in the order they joined.
 */
data class Account(val sendFrom: String, val numbers: List<LinkedNumber>) {
    /** The default's entry. */
    val sender: LinkedNumber? get() = numbers.firstOrNull { it.number == sendFrom }

    fun toJson(): JSONObject = JSONObject().apply {
        put("sendFrom", sendFrom)
        put("numbers", org.json.JSONArray().apply { numbers.forEach { put(it.toJson()) } })
    }

    /** With [number] the default, as the server answers `PUT /api/v1/account/default` (used offline, by the debug hook). */
    fun makingDefault(number: String): Account =
        if (numbers.none { it.number == number }) this
        else Account(number, numbers.map { it.copy(isDefault = it.number == number) })

    /** Without [number]; the oldest left becomes the default when it was. The last stays. */
    fun removing(number: String): Account {
        if (numbers.size <= 1 || numbers.none { it.number == number }) return this
        val rest = numbers.filter { it.number != number }
        return if (sendFrom == number) Account(rest.first().number, rest.mapIndexed { i, n -> n.copy(isDefault = i == 0) }) else Account(sendFrom, rest)
    }

    /** With [number] added last, unless it is there. */
    fun adding(number: String, handle: String?): Account =
        if (numbers.any { it.number == number }) this else Account(sendFrom, numbers + LinkedNumber(number, handle, false))

    companion object {
        /** The account in [o] (an account answer, or a claim's), or null when it has none. */
        fun fromJson(o: JSONObject?): Account? {
            val list = o?.optJSONArray("numbers") ?: return null
            val numbers = (0 until list.length()).mapNotNull { i ->
                val n = list.optJSONObject(i) ?: return@mapNotNull null
                val number = n.optStringOrNull("number") ?: return@mapNotNull null
                LinkedNumber(number, DeepLink.handle(n.optStringOrNull("handle")), n.optBoolean("default", false))
            }
            if (numbers.isEmpty()) return null
            val sendFrom = o.optStringOrNull("sendFrom")?.takeIf { s -> numbers.any { it.number == s } }
                ?: numbers.firstOrNull { it.isDefault }?.number
                ?: numbers.first().number
            return Account(sendFrom, numbers.map { it.copy(isDefault = it.number == sendFrom) })
        }

        fun parse(text: String?): Account? = text?.let { runCatching { fromJson(JSONObject(it)) }.getOrNull() }
    }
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

/**
 * The cover sheets the compose sheet offers, in the board's order
 * (docs/design/cover-sheets.md), as ios/Shared/Models.swift. [dataForm] is the
 * `data-form` value; a form the renderer does not know yet falls back to the
 * plain sheet.
 */
enum class FaxForm(val dataForm: String?, val label: String) {
    NONE(null, "NONE"),
    STANDARD("standard", "STANDARD"),
    BANNER("banner", "BANNER"),
    URGENT("urgent", "URGENT"),
    LIGHT("light", "LIGHT"),
    ADDRESSED("addressed", "ADDRESSED"),
    COUNT("count", "PAGE COUNT"),
    INVERSE("inverse", "INVERSE"),
    ATTENTION("attention", "ATTENTION"),
    POSTER("poster", "POSTER"),
    STAMP("stamp", "STAMP"),
    ROUTING("routing", "ROUTING SLIP"),
    PHONE("phone", "WHILE YOU WERE OUT"),
    GIFT("gift", "GIFT TAG"),
    ;

    /**
     * The form's check boxes, in the order its template prints them
     * (server/public/render/README.md, "Forms"). They go in the payload's
     * `data-checks`.
     */
    val checks: List<String>
        get() = when (this) {
            STANDARD -> listOf("urgent", "reply", "review", "no-reply")
            BANNER -> listOf("urgent", "reply", "review", "comment")
            URGENT -> listOf("reply")
            STAMP -> listOf("keep", "reply", "pass-on", "shred")
            PHONE -> listOf("faxed", "reply", "again", "urgent")
            GIFT -> listOf("wait", "care", "reply")
            else -> emptyList()
        }

    /** False for a form whose template has no RE line: an RE is not printed. */
    val printsRe: Boolean get() = this != PHONE && this != ROUTING

    /** The raw value, as iOS's `FaxForm.rawValue`. */
    val raw: String get() = dataForm ?: "none"

    companion object {
        fun of(raw: String?): FaxForm? = entries.firstOrNull { it.raw == raw }
    }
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
