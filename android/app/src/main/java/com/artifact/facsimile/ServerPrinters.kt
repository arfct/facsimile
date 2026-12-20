package com.artifact.facsimile

import android.content.Context
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONArray
import org.json.JSONObject

/**
 * An Epson TM-m30III that fetches faxes from the server itself, by Server
 * Direct Print: a machine of its own on the account, claimed by this phone
 * (`ADD BY SERVER`). docs/plans/2026-12-20-epson-server-direct-print.md,
 * decisions 1, 10 and 11.
 *
 * [epsonId] is the printer's credential, typed into its Web Config page. It
 * comes only in the claim's answer, so it is kept, sealed as the machine
 * token is ([TokenVault]). It is never logged.
 */
data class ServerPrinter(val id: String, val name: String, val epsonId: String, val server: String, val added: Long) {
    override fun toString(): String = "ServerPrinter($id)"
}

/** The claim's text and the server's answer, kept apart from the network so they are tested. As iOS's ServerPrinter.swift. */
object ServerPrinterSetup {
    const val NAME = "TM-M30III"
    const val KIND = "bridge"
    const val WIDTH = 576
    const val TRANSPORT = "epson-sdp"
    /** Seconds between the printer's requests (plan, decision 9). */
    const val INTERVAL = 5
    const val PATH = "/api/v1/machines"

    /** The claim's body: the printer joins this machine's address. */
    fun body(number: String): JSONObject = JSONObject()
        .put("name", NAME)
        .put("number", number)
        .put("kind", KIND)
        .put("width", WIDTH)
        .put("transport", TRANSPORT)

    /** The printer's machine and its ID; an answer without `epson_id` is [ServerPrinterFailure.NoId]. */
    fun parse(text: String, server: String, now: Long = System.currentTimeMillis()): ServerPrinter {
        val o = runCatching { JSONObject(text) }.getOrNull() ?: throw ServerPrinterFailure.NoId
        val id = o.optStringOrNull("id") ?: throw ServerPrinterFailure.NoId
        val epsonId = o.optStringOrNull("epson_id") ?: throw ServerPrinterFailure.NoId
        return ServerPrinter(id, o.optStringOrNull("name") ?: NAME, epsonId, server, now)
    }

    /**
     * The URL the printer posts to: `print.facsimile.fyi` for the public server
     * (its own host, plan decision 2), else the server's own origin.
     */
    fun url(server: String): String {
        val trimmed = server.trimEnd('/')
        val host = runCatching { java.net.URI(trimmed).host?.lowercase() }.getOrNull()
        return if (host == "facsimile.fyi" || host == "print.facsimile.fyi") "https://print.facsimile.fyi/v1/epson" else "$trimmed/v1/epson"
    }

    /** What to do at the printer, in order. */
    val STEPS = listOf(
        "IN A BROWSER ON THE PRINTER'S NETWORK, OPEN HTTP://<PRINTER ADDRESS>/ AND SIGN IN.",
        "OPEN TM-INTELLIGENT, THEN SERVER DIRECT PRINT.",
        "UNDER SERVER 1, TYPE THE URL, INTERVAL 5 AND THE ID ABOVE.",
        "CHECK SERVER AUTHENTICATION, THEN PRESS SET.",
    )

    const val EXPLANATION = "THE PRINTER GETS FAXES FROM THE SERVER ITSELF, OVER ITS OWN NETWORK, WITH THIS PHONE OFF OR AWAY. IT BECOMES A MACHINE ON THIS ACCOUNT."

    const val DUPLICATE_NOTE = "THIS PRINTER NOW GETS FAXES FROM THE SERVER. STOP PRINTING THEM FROM THIS PHONE?"

    /**
     * Decision 11: a TM-m30III on this phone's list that prints faxes would print
     * each fax twice. The phone cannot tell it is the same one, so it asks. The
     * default prints whether or not PRINTS FAXES is on, so it counts.
     */
    fun duplicates(printers: List<SavedPrinter>, default: String?): List<SavedPrinter> =
        printers.filter { it.profile == PrinterProfile.TM_M30III && (it.enabled || PrinterBook.isDefault(it, default)) }

    /** The list's status, from the account's machines' `seen`. */
    fun status(seen: String?): String = if (seen == null) "WAITING FOR THE PRINTER" else "CONNECTED"

    /** The records as kept: the ID sealed with [seal]. */
    fun encode(list: List<ServerPrinter>, seal: (String) -> String): String = JSONArray().apply {
        for (p in list) put(
            JSONObject()
                .put("id", p.id)
                .put("name", p.name)
                .put("epsonId", seal(p.epsonId))
                .put("server", p.server)
                .put("added", p.added),
        )
    }.toString()

    /** The records kept; one whose ID does not open is dropped. */
    fun decode(text: String?, open: (String) -> String?): List<ServerPrinter> {
        if (text.isNullOrEmpty()) return emptyList()
        val a = runCatching { JSONArray(text) }.getOrNull() ?: return emptyList()
        return (0 until a.length()).mapNotNull { i ->
            val o = a.optJSONObject(i) ?: return@mapNotNull null
            val id = o.optStringOrNull("id") ?: return@mapNotNull null
            val epsonId = o.optStringOrNull("epsonId")?.let(open) ?: return@mapNotNull null
            ServerPrinter(id, o.optStringOrNull("name") ?: NAME, epsonId, o.optString("server"), o.optLong("added"))
        }
    }
}

/** What can go wrong adding a printer by server. The messages are the page's. */
sealed class ServerPrinterFailure(message: String) : Exception(message) {
    object NotSupported : ServerPrinterFailure("THE SERVER DOES NOT SUPPORT THIS YET.")
    object NotSetUp : ServerPrinterFailure("SET UP THIS PHONE'S FAX NO. FIRST.")
    object Unverified : ServerPrinterFailure("THIS MACHINE IS NOT VERIFIED. CLAIM ITS NUMBER AGAIN FIRST.")
    object NoId : ServerPrinterFailure("THE SERVER GAVE NO ID FOR THE PRINTER. TRY AGAIN LATER.")
    object Offline : ServerPrinterFailure(ClaimFailure.Offline.message.orEmpty())
    class Other(detail: String) : ServerPrinterFailure("NOT ADDED. ${detail.uppercase()}")

    companion object {
        fun from(e: Throwable): ServerPrinterFailure = when (e) {
            is ServerPrinterFailure -> e
            is ApiError -> when {
                e.status == 400 && (e.body == "bad-transport" || e.body == "bad-kind") -> NotSupported
                e.status == 401 || e.status == 403 -> Unverified
                else -> Other("${e.status} ${e.body}")
            }
            else -> if (ClaimFailure.from(e) == ClaimFailure.Offline) Offline else Other(e.message ?: e.javaClass.simpleName)
        }
    }
}

/**
 * The printers this phone added by server, kept in their own preferences with
 * each ID sealed by [TokenVault], and what the server last said of each.
 */
class ServerPrinters internal constructor(
    private val read: () -> String?,
    private val write: (String?) -> Unit,
    private val seal: (String) -> String,
    private val open: (String) -> String?,
) {
    private val _list = MutableStateFlow(ServerPrinterSetup.decode(read(), open))
    val list: StateFlow<List<ServerPrinter>> = _list.asStateFlow()

    /** Each printer's `seen` from the account's machines; one listed without it has not asked yet. */
    private val _seen = MutableStateFlow<Map<String, String>>(emptyMap())
    val seen: StateFlow<Map<String, String>> = _seen.asStateFlow()

    fun printer(id: String): ServerPrinter? = _list.value.firstOrNull { it.id == id }

    fun status(id: String): String = ServerPrinterSetup.status(_seen.value[id])

    /** Keeps [p], replacing one with its ID. */
    fun add(p: ServerPrinter) {
        _list.value = _list.value.filter { it.id != p.id } + p
        save()
    }

    /** Forgets [id] on this phone. The server has no call to take a machine off the account. */
    fun remove(id: String) {
        _list.value = _list.value.filter { it.id != id }
        _seen.value = _seen.value - id
        save()
    }

    /** Takes the account's machines' `seen`. */
    fun update(machines: List<AccountMachine>) {
        val ids = _list.value.map { it.id }.toSet()
        _seen.value = machines.filter { it.id in ids && it.seen != null }.associate { it.id to it.seen!! }
    }

    fun debugReplace(list: List<ServerPrinter>, seen: Map<String, String> = emptyMap()) {
        _list.value = list
        _seen.value = seen
        save()
    }

    private fun save() {
        write(if (_list.value.isEmpty()) null else ServerPrinterSetup.encode(_list.value, seal))
    }

    /** ADD BY SERVER: claims the printer on [config]'s address and keeps its ID. Throws a [ServerPrinterFailure]. */
    suspend fun claim(config: MachineConfig?): ServerPrinter {
        if (config == null || !config.isRegistered) throw ServerPrinterFailure.NotSetUp
        try {
            val text = ApiClient(config.server, config.token).claimServerPrinter(config.number)
            val p = ServerPrinterSetup.parse(text, config.server)
            add(p)
            logInfo(Tag.MACHINE, "Added a printer by server: ${p.id}")
            return p
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val failure = ServerPrinterFailure.from(e)
            logError(Tag.MACHINE, "Printer by server not added: ${failure.message}")
            throw failure
        }
    }

    /** Reads the account's machines for each printer's status. */
    suspend fun refresh(config: MachineConfig?) {
        if (_list.value.isEmpty() || config == null || !config.isRegistered) return
        try {
            update(ApiClient(config.server, config.token).accountMachines())
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.MACHINE, "Account machines not read: ${e.message}")
        }
    }

    companion object {
        @Volatile private var instance: ServerPrinters? = null

        fun get(context: Context): ServerPrinters = instance ?: synchronized(this) {
            instance ?: run {
                val prefs = context.applicationContext.getSharedPreferences("server_printers", Context.MODE_PRIVATE)
                ServerPrinters(
                    read = { prefs.getString("list", null) },
                    write = { prefs.edit().putString("list", it).commit() },
                    seal = TokenVault::seal,
                    open = TokenVault::open,
                ).also { instance = it }
            }
        }
    }
}
