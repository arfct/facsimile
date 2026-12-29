package com.artifact.facsimile

import android.content.Context
import android.graphics.Bitmap
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * One of the account's other machines, from `GET /api/v1/account/machines`
 * (docs/plans/2026-12-19-print-to-myself.md, "API"). [seen] is an ISO date.
 */
data class AccountMachine(val id: String, val name: String, val kind: String?, val number: String?, val seen: String? = null) {
    companion object {
        /** The answer's machines, in its order (most recently seen first); one without an ID or name is skipped. */
        fun parseList(text: String): List<AccountMachine> {
            val list = JSONObject(text).optJSONArray("machines") ?: JSONArray()
            return (0 until list.length()).mapNotNull { i ->
                val o = list.optJSONObject(i) ?: return@mapNotNull null
                val id = o.optStringOrNull("id") ?: return@mapNotNull null
                val name = o.optStringOrNull("name") ?: return@mapNotNull null
                AccountMachine(id, name, o.optStringOrNull("kind"), o.optStringOrNull("number"), o.optStringOrNull("seen"))
            }
        }
    }
}

/**
 * A device MYSELF prints on, picked from the device list (Decision 2 of
 * docs/plans/2026-12-19-print-to-myself.md). This phone's devices print
 * here, without the server; a [Remote] machine gets the fax through the
 * server, to it alone.
 */
sealed interface SelfTarget {
    /** The name the TO row shows after `MYSELF: `. */
    val label: String

    /** Printed on this phone: drawn here, kept on the roll, and printed on the one printer picked. */
    val isLocal: Boolean get() = this !is Remote

    /** Kept on the roll, not printed. */
    data object OnScreen : SelfTarget {
        override val label: String get() = "ON SCREEN"
    }

    /** A printer in MACHINES, on or off. */
    data class Saved(val address: String, val name: String) : SelfTarget {
        override val label: String get() = name.uppercase()
    }

    /** A Bluetooth printer the scan found, not in MACHINES: added switched off, then printed on. */
    data class NearbyBluetooth(val device: FoundDevice) : SelfTarget {
        override val label: String get() = (PrinterProfile.modelName(device.name) ?: device.name).uppercase()
    }

    /** A network printer that answered the status probe, not in MACHINES: added switched off, then printed on. */
    data class NearbyNetwork(val probe: NetPrinter.Probe) : SelfTarget {
        override val label: String get() = NetPrinter.nameFor(probe.profile).uppercase()
    }

    /** Another machine of the account. */
    data class Remote(val machineId: String, val name: String) : SelfTarget {
        override val label: String get() = name.uppercase()
    }
}

/** The device list's pure rules: which nearby devices it offers, and the sheet a local self send draws. */
object SelfDevices {
    /**
     * Bluetooth devices clearly printers: a known model by name, or a printer
     * service the app speaks. A printer's name alone (NAME) is a guess, and
     * OTHER is no printer; both are left out. Saved ones are left out too.
     */
    fun nearbyBluetooth(found: List<FoundDevice>, saved: List<SavedPrinter>): List<FoundDevice> =
        found.filter { d -> d.match.rank in CONFIDENT && saved.none { BackgroundPrinting.sameAddress(it.address, d.address) } }
            .distinctBy { it.address.uppercase() }

    /** Network hosts that answered the probe, less the ones in MACHINES. */
    fun nearbyNetwork(found: List<NetPrinter.Probe>, saved: List<SavedPrinter>): List<NetPrinter.Probe> =
        found.filter { p -> saved.none { BackgroundPrinting.sameAddress(it.address, p.address) } }
            .distinctBy { it.address.uppercase() }

    val CONFIDENT = setOf(PrinterMatch.Rank.MODEL, PrinterMatch.Rank.SERVICE)

    /**
     * The transmission a local self send is drawn from: the shape a poll
     * carries, marked `self` so the renderer draws the payload alone on
     * `_bare.html`, with no TTI line and no form.
     */
    fun transmission(id: String, from: Party, html: String, photos: Int, date: Instant): JSONObject = JSONObject().apply {
        put("id", id)
        put("ref", REF)
        put("from", from.toJson())
        put("date", date.toString())
        put("html", html)
        put("photos", photos)
        put("self", true)
    }

    /** The reference a local self send is saved under: it went through no server, so it has no number. */
    const val REF = "SELF"
}

/**
 * Prints a self send on this phone (Decision 2, "This phone"): draws it
 * with the bundled renderer, keeps it on the roll like a fax received, and
 * prints it on the one printer picked. Nothing goes to the server and
 * nothing is kept in SENT.
 */
object SelfPrint {
    class Failure(message: String) : Exception(message)

    /** Returns null when it printed (or, ON SCREEN, is on the roll), else the printer's error. Throws when it cannot be drawn. */
    suspend fun print(
        context: Context,
        config: MachineConfig,
        target: SelfTarget,
        re: String?,
        message: String?,
        images: List<Bitmap>,
        dithers: List<Dither.Choice>,
    ): String? {
        val jpegs = withContext(Dispatchers.Default) { images.map { ImageScaler.jpeg(it) ?: throw Failure("PHOTO OVER 2 MB") } }
        return print(context, config, target, Payload.html(FaxForm.NONE, re, message, jpegs.indices.map { dithers.getOrNull(it) ?: Dither.Choice() }), jpegs)
    }

    /** The same from a payload already made, [html] and its [jpegs]: an attached fax ([AttachedFax]) prints as it was kept. */
    suspend fun print(context: Context, config: MachineConfig, target: SelfTarget, html: String, jpegs: List<ByteArray>): String? {
        require(target.isLocal)
        val app = context.applicationContext
        val machine = Machine.get(app)
        val printer = Printer.get(app)
        // The printer is added before the sheet is drawn, so it is in MACHINES even when drawing fails.
        val address = when (target) {
            SelfTarget.OnScreen -> null
            is SelfTarget.Saved -> target.address
            is SelfTarget.NearbyBluetooth -> addOff(printer, printer.add(target.device, connect = false))
            is SelfTarget.NearbyNetwork -> addOff(printer, printer.addNetwork(target.probe.address, target.probe.profile))
            is SelfTarget.Remote -> null
        }
        val id = Machine.newId()
        val now = Instant.now()
        val from = config.fromParty()
        val t = SelfDevices.transmission(id, from, html, jpegs.size, now)
        val photos = jpegs.map { FaxRenderer.dataUrl(it, "image/jpeg") }
        val result = FaxRenderer.render(app, t, photos, config.width)
        val saved = withContext(Dispatchers.IO) {
            machine.store.saveFax(
                id, result.png, result.bitmap.width, result.bitmap.height, SelfDevices.REF, from, now.toString(),
                source = FaxSource(t, jpegs.map { FaxSource.Photo(it, "image/jpeg") }),
            )
        }
        logInfo(Tag.SHARE, "Drew self send $id as ${saved.width}x${saved.height} for ${if (address == null) "ON SCREEN" else "one printer"}")
        machine.refreshWidgets()
        machine.arrive(saved)
        if (address == null) return null
        return try {
            printer.printOnly(saved, address)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            e.message ?: e.javaClass.simpleName
        }
    }

    /** A nearby printer goes into MACHINES switched off (ALSO PRINTS FAXES off), never the default. */
    private fun addOff(printer: Printer, p: SavedPrinter): String {
        if (!printer.isDefault(p.address)) printer.setEnabled(p.address, false)
        logInfo(Tag.PRINTER, "Added ${p.name} switched off, for a self send")
        return p.address
    }
}
