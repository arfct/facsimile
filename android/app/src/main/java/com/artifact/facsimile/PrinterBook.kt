package com.artifact.facsimile

import org.json.JSONArray
import org.json.JSONObject

/**
 * The printers added on this phone and what each still has to print, kept free of Android so it
 * can be tested. docs/plans/2026-12-13-fast-multi-printer.md, "More than one printer".
 *
 * Stored in the `printers` preferences: `list`, a JSON array of [SavedPrinter], and `queues`, a
 * JSON object from a printer's address to the IDs of the faxes it has yet to print, oldest first.
 */
internal object PrinterBook {
    fun encode(printers: List<SavedPrinter>): String = JSONArray().apply {
        for (p in printers) put(JSONObject().apply {
            put("address", p.address)
            put("name", p.name)
            put("transport", p.transport.name)
            p.dialect?.let { put("dialect", it.name) }
            put("guessed", p.guessed)
            put("profile", p.profile.name)
            put("enabled", p.enabled)
            put("storeBands", p.storeBands)
            put("rotate", p.rotate)
            put("cut", p.cut)
            put("beep", p.beep)
            put("storeBandsSet", p.storeBandsSet)
        })
    }.toString()

    fun decode(json: String?): List<SavedPrinter> {
        if (json.isNullOrBlank()) return emptyList()
        val array = runCatching { JSONArray(json) }.getOrNull() ?: return emptyList()
        return (0 until array.length()).mapNotNull { i ->
            val o = array.optJSONObject(i) ?: return@mapNotNull null
            val address = o.optString("address").takeIf { it.isNotBlank() } ?: return@mapNotNull null
            val name = o.optString("name").ifBlank { address }
            val profile = enumOr(o.optString("profile"), PrinterProfile.forName(name))
            val (storeBands, storeBandsSet) = storeBandsOf(o, profile)
            SavedPrinter(
                address = address,
                name = name,
                transport = enumOr(o.optString("transport"), PrinterTransport.LE),
                dialect = o.optString("dialect").takeIf { it.isNotBlank() }?.let { runCatching { PrinterDialect.valueOf(it) }.getOrNull() },
                guessed = o.optBoolean("guessed", false),
                profile = profile,
                enabled = o.optBoolean("enabled", true),
                storeBands = storeBands,
                // Saved before CUT (no "cut"): the model's ROTATE, as the NT-861's default changed to on with it.
                rotate = if (o.has("cut")) o.optBoolean("rotate", profile.rotatesByDefault) else profile.rotatesByDefault,
                cut = o.optBoolean("cut", true),
                beep = o.optBoolean("beep", false),
                storeBandsSet = storeBandsSet,
            )
        }.distinctBy { it.address.uppercase() }
    }

    /**
     * STORE THEN PRINT and whether it was set by hand. Saved with `storeBandsSet`: both as saved.
     * Saved before it: a TM-m30III
     * takes the default, on since 2026-12-20 (an off there cannot be told from the old default, and
     * on is what was asked for); any other model keeps its value, set by hand when it differs from
     * the default. Same as iOS's `PrinterChoice.init(from:)`.
     */
    private fun storeBandsOf(o: JSONObject, profile: PrinterProfile): Pair<Boolean, Boolean> {
        val default = profile.storesBandsByDefault
        if (o.has("storeBandsSet")) return o.optBoolean("storeBands", default) to o.optBoolean("storeBandsSet", false)
        if (profile == PrinterProfile.TM_M30III || !o.has("storeBands")) return default to false
        val saved = o.optBoolean("storeBands", default)
        return saved to (saved != default)
    }

    /**
     * [p] as the model a network probe's `GS I` answer names ([NetPrinter.profileFor]), when that
     * is the TM-m30III (EPSON, TM-m30III) or the NT-861 (ZYWELL, P80) and [p] was saved as another:
     * an older build saved a network TM-m30III as the NT-861. It takes the model's name; its
     * switches stay, but STORE THEN PRINT takes the model's default unless set by hand. Null when
     * nothing changes. docs/plans/2026-12-18-epson-tm-m30iii.md.
     */
    fun reidentify(p: SavedPrinter, maker: String?, model: String?): SavedPrinter? {
        if (p.transport != PrinterTransport.NETWORK || (maker == null && model == null)) return null
        val found = NetPrinter.profileFor(maker, model)
        if (found != PrinterProfile.TM_M30III && found != PrinterProfile.NT861) return null
        if (found == p.profile) return null
        return p.copy(
            profile = found,
            name = NetPrinter.nameFor(found),
            storeBands = if (p.storeBandsSet) p.storeBands else found.storesBandsByDefault,
        )
    }

    /**
     * Adds [p], or replaces the printer at its address keeping its place, its switches and its
     * model: a printer saved as one profile keeps it (docs/plans/2026-12-18-epson-tm-m30iii.md).
     */
    fun add(list: List<SavedPrinter>, p: SavedPrinter): List<SavedPrinter> {
        val i = list.indexOfFirst { BackgroundPrinting.sameAddress(it.address, p.address) }
        return if (i < 0) list + p else list.toMutableList().also { it[i] = p.copy(profile = list[i].profile, enabled = list[i].enabled, storeBands = list[i].storeBands, storeBandsSet = list[i].storeBandsSet, rotate = list[i].rotate, cut = list[i].cut, beep = list[i].beep) }
    }

    /** The printer at [old] now at [new], in its place, with its switches. */
    fun readdress(list: List<SavedPrinter>, old: String, new: String): List<SavedPrinter> =
        list.map { if (BackgroundPrinting.sameAddress(it.address, old)) it.copy(address = new) else it }

    fun remove(list: List<SavedPrinter>, address: String): List<SavedPrinter> =
        list.filterNot { BackgroundPrinting.sameAddress(it.address, address) }

    /**
     * From one printer per phone: the saved printer (if any) is the list, and every fax marked
     * unprinted waits for it. Returns the list and the queues.
     */
    fun migrate(legacy: SavedPrinter?, unprinted: List<String>): Pair<List<SavedPrinter>, PrintQueues> {
        if (legacy == null) return emptyList<SavedPrinter>() to PrintQueues()
        return listOf(legacy) to PrintQueues(if (unprinted.isEmpty()) emptyMap() else mapOf(legacy.address to unprinted.distinct()))
    }

    // The default machine: ON SCREEN (null) or one printer. It gets every fax; a printer that is
    // the default is always on. docs/plans/2026-12-13-fast-multi-printer.md, "Machines".

    /** Stored in the `default` preference for ON SCREEN; a printer is stored by its address. */
    const val ON_SCREEN = "on-screen"

    fun encodeDefault(address: String?): String = address ?: ON_SCREEN

    /**
     * The default from what is stored: ON SCREEN (null), or a printer in [list]. Nothing stored
     * (a new install, or one from before machines) makes the first printer that is on the
     * default, or ON SCREEN with none. A printer no longer in the list falls back to ON SCREEN.
     */
    fun defaultOf(stored: String?, list: List<SavedPrinter>): String? = when (stored) {
        null -> list.firstOrNull { it.enabled }?.address
        ON_SCREEN -> null
        else -> list.firstOrNull { BackgroundPrinting.sameAddress(it.address, stored) }?.address
    }

    /** [address] made the default: that printer turns on. ON SCREEN (null) changes no printer. */
    fun makeDefault(list: List<SavedPrinter>, address: String?): List<SavedPrinter> =
        if (address == null) list else list.map { if (BackgroundPrinting.sameAddress(it.address, address)) it.copy(enabled = true) else it }

    fun isDefault(p: SavedPrinter, default: String?): Boolean = default != null && BackgroundPrinting.sameAddress(p.address, default)

    /** The printers a received fax goes to: the default, and every other printer that is on. */
    fun receivers(list: List<SavedPrinter>, default: String?): List<SavedPrinter> =
        list.filter { it.enabled || isDefault(it, default) }

    private inline fun <reified E : Enum<E>> enumOr(name: String, fallback: E): E =
        runCatching { enumValueOf<E>(name) }.getOrDefault(fallback)
}

/** Each printer's faxes still to print, oldest first, by the printer's address. Immutable. */
data class PrintQueues(val waiting: Map<String, List<String>> = emptyMap()) {
    /** The faxes [address] has to print. */
    fun of(address: String): List<String> = waiting.entries.firstOrNull { BackgroundPrinting.sameAddress(it.key, address) }?.value.orEmpty()

    /** Queues [fax] on each of [printers] that is on: the fan-out of a received fax. */
    fun add(fax: String, printers: List<SavedPrinter>): PrintQueues {
        var next = this
        for (p in printers.filter { it.enabled }) next = next.add(fax, p.address)
        return next
    }

    fun add(fax: String, address: String): PrintQueues {
        val list = of(address)
        return if (fax in list) this else with(address, list + fax)
    }

    /** [address] printed [fax]. */
    fun done(fax: String, address: String): PrintQueues = with(address, of(address) - fax)

    /** [address] is removed or turned off: nothing waits for it. */
    /** What waited for [old] now waits for [new]. */
    fun readdress(old: String, new: String): PrintQueues {
        val list = of(old)
        return if (list.isEmpty()) this else drop(old).with(new, list)
    }

    fun drop(address: String): PrintQueues =
        PrintQueues(waiting.filterKeys { !BackgroundPrinting.sameAddress(it, address) })

    /** True when some printer among [printers] that is on still has to print [fax]. */
    fun waits(fax: String, printers: List<SavedPrinter>): Boolean =
        printers.any { it.enabled && fax in of(it.address) }

    /** Faxes waiting on printers that are on. */
    fun count(printers: List<SavedPrinter>): Int = printers.filter { it.enabled }.sumOf { of(it.address).size }

    private fun with(address: String, list: List<String>): PrintQueues {
        val rest = waiting.filterKeys { !BackgroundPrinting.sameAddress(it, address) }
        return PrintQueues(if (list.isEmpty()) rest else rest + (address to list))
    }

    fun encode(): String = JSONObject().apply {
        for ((address, ids) in waiting) put(address, JSONArray(ids))
    }.toString()

    companion object {
        fun decode(json: String?): PrintQueues {
            if (json.isNullOrBlank()) return PrintQueues()
            val o = runCatching { JSONObject(json) }.getOrNull() ?: return PrintQueues()
            val map = o.keys().asSequence().associateWith { k ->
                val a = o.optJSONArray(k) ?: JSONArray()
                (0 until a.length()).map { a.getString(it) }
            }.filterValues { it.isNotEmpty() }
            return PrintQueues(map)
        }
    }
}
