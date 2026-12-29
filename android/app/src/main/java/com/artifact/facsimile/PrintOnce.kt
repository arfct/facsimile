package com.artifact.facsimile

import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone

// Printing each fax once, on the nearest printer: the rules, free of Android so they can be
// tested. docs/plans/2026-12-19-print-once-nearest.md. Same as ios/Facsimile/Printer/PrintOnce.swift.

/** How much of a job reached a printer before it ended. */
enum class PrintSent { NOTHING, PART, ALL }

/** One received fax's print job. */
data class PrintJob(
    val state: State = State.WAITING,
    /** The address of the printer it is on, was printed on, or is held for. */
    val printer: String? = null,
    val printerName: String? = null,
    /** It may only print on [printer]: part of it is on that printer's paper. */
    val held: Boolean = false,
    /** The last failure, short. */
    val reason: String? = null,
    /** When it printed, in epoch milliseconds. */
    val at: Long? = null,
    val tries: Int = 0,
    /**
     * The person picked [printer] (PRINT TO, or MYSELF): it is never freed for another.
     * docs/plans/2026-12-29-print-to-menu.md.
     */
    val chosen: Boolean = false,
) {
    enum class State { WAITING, PRINTING, PRINTED, UNCONFIRMED, FAILED }

    /** Still to print. */
    val isOpen: Boolean get() = state == State.WAITING || state == State.PRINTING

    fun isOn(address: String): Boolean = BackgroundPrinting.sameAddress(printer, address)
}

/** Every fax's print job, by fax ID. A fax has one job, not one per printer. Immutable. */
data class PrintJobs(val jobs: Map<String, PrintJob> = emptyMap()) {
    operator fun get(fax: String): PrintJob? = jobs[fax]

    /** Faxes waiting for a printer or printing. */
    val open: Set<String> get() = jobs.filterValues { it.isOpen }.keys
    val waitingCount: Int get() = jobs.values.count { it.state == PrintJob.State.WAITING }

    /** Queues a fax just received. One received before keeps its job. */
    fun received(fax: String): PrintJobs = if (fax in jobs) this else with(fax, PrintJob())

    /** PRINT from the fax's menu: a new job, on any printer. One printing now stays. */
    fun again(fax: String): PrintJobs = if (jobs[fax]?.state == PrintJob.State.PRINTING) this else with(fax, PrintJob())

    /**
     * The one claim: a waiting job becomes this printer's. Null when it is not waiting (another
     * has it, or it is done), or is held for another.
     */
    fun claim(fax: String, printer: String, name: String): PrintJobs? {
        val job = jobs[fax] ?: return null
        if (job.state != PrintJob.State.WAITING || (job.held && !job.isOn(printer))) return null
        return with(fax, job.copy(state = PrintJob.State.PRINTING, printer = printer, printerName = name))
    }

    /** The claimed job ended; [error] null when it printed. */
    fun settle(fax: String, sent: PrintSent, error: String?, permanent: Boolean = false, now: Long = System.currentTimeMillis()): PrintJobs {
        val job = jobs[fax] ?: return this
        if (job.state != PrintJob.State.PRINTING) return this
        val tried = job.copy(tries = job.tries + 1)
        return with(fax, when (PrintOnce.outcome(sent, failed = error != null, permanent = permanent)) {
            PrintOnce.Outcome.PRINTED -> tried.copy(state = PrintJob.State.PRINTED, at = now, reason = null, held = false)
            PrintOnce.Outcome.UNCONFIRMED -> tried.copy(state = PrintJob.State.UNCONFIRMED, at = now, reason = error, held = false)
            PrintOnce.Outcome.RETRY_HERE -> tried.copy(state = PrintJob.State.WAITING, held = true, reason = error)
            PrintOnce.Outcome.RETRY_ANYWHERE -> tried.copy(state = PrintJob.State.WAITING, held = job.chosen, reason = error)
            PrintOnce.Outcome.GAVE_UP -> tried.copy(state = PrintJob.State.FAILED, held = false, reason = error)
        })
    }

    /**
     * PRINT TO and MYSELF: the fax prints on this one printer, claimed now rather than left for the nearest,
     * and held for it. Null while it is printing. docs/plans/2026-12-19-print-to-myself.md.
     */
    fun claimOnly(fax: String, printer: String, name: String): PrintJobs? {
        if (jobs[fax]?.state == PrintJob.State.PRINTING) return null
        return with(fax, PrintJob(PrintJob.State.PRINTING, printer, name, held = true, chosen = true))
    }

    /**
     * A PRINT TO or MYSELF print ended. What is to print again waits for its printer alone while [keep] (the
     * printer prints faxes); with the printer off, nothing waits and the job has failed.
     */
    fun settleOnly(fax: String, sent: PrintSent, error: String?, keep: Boolean, permanent: Boolean = false, now: Long = System.currentTimeMillis()): PrintJobs {
        val out = settle(fax, sent, error, permanent, now)
        val job = out[fax] ?: return out
        if (job.state != PrintJob.State.WAITING) return out
        return out.with(fax, if (keep) job.copy(held = true) else job.copy(state = PrintJob.State.FAILED, held = false))
    }

    /**
     * At launch: a job left printing was cut off with the app. How much of it went is not known,
     * so it waits for the same printer.
     */
    fun recovered(): PrintJobs = PrintJobs(jobs.mapValues { (_, j) ->
        if (j.state == PrintJob.State.PRINTING) j.copy(state = PrintJob.State.WAITING, held = j.printer != null, reason = "CUT SHORT") else j
    })

    /**
     * After a printer is turned off or removed, with the [printers] that still print faxes: what
     * was held for one no longer among them is free, unless the person chose that printer, when
     * it has failed. With none left, nothing waits. A job
     * printing now is left to end.
     */
    fun released(printers: Collection<String>): PrintJobs {
        val out = jobs.toMutableMap()
        for ((fax, job) in jobs) {
            if (job.state != PrintJob.State.WAITING) continue
            if (job.chosen && printers.none { job.isOn(it) }) out[fax] = job.copy(state = PrintJob.State.FAILED, held = false)
            else if (printers.isEmpty()) out.remove(fax)
            else if (job.held && printers.none { job.isOn(it) }) out[fax] = job.copy(held = false)
        }
        return PrintJobs(out)
    }

    /** The printer at [old] is now at [new]. */
    fun readdress(old: String, new: String): PrintJobs =
        PrintJobs(jobs.mapValues { (_, j) -> if (j.isOn(old)) j.copy(printer = new) else j })

    /** When each printer last printed, by upper-case address. */
    val lastPrinted: Map<String, Long>
        get() {
            val out = mutableMapOf<String, Long>()
            for (j in jobs.values) {
                val p = j.printer?.trim()?.uppercase() ?: continue
                val at = j.at ?: continue
                out[p] = maxOf(out[p] ?: Long.MIN_VALUE, at)
            }
            return out
        }

    /** Faxes [printer] may yet print: printing on it, held for it, or waiting for whichever is nearest. */
    fun count(printer: String): Int =
        jobs.values.count { it.isOpen && (it.isOn(printer) || (it.state == PrintJob.State.WAITING && !it.held)) }

    /**
     * The fax deleted from the roll: its job goes, unless it is printing, when DELETE is not
     * offered (docs/plans/2026-12-21-print-and-delete.md, decision 3).
     */
    fun deleted(fax: String): PrintJobs {
        val job = jobs[fax] ?: return this
        if (job.state == PrintJob.State.PRINTING) return this
        return PrintJobs(jobs - fax)
    }

    /** Whether [fax] is on a printer now: no DELETE then. */
    fun isPrinting(fax: String): Boolean = jobs[fax]?.state == PrintJob.State.PRINTING

    /** Keeps the jobs of faxes still on the roll. */
    fun kept(faxes: Set<String>): PrintJobs = PrintJobs(jobs.filterKeys { it in faxes })

    private fun with(fax: String, job: PrintJob): PrintJobs = PrintJobs(jobs + (fax to job))

    fun encode(): String = JSONObject().apply {
        for ((fax, j) in jobs) put(fax, JSONObject().apply {
            put("state", j.state.name.lowercase())
            j.printer?.let { put("printer", it) }
            j.printerName?.let { put("printerName", it) }
            if (j.held) put("held", true)
            if (j.chosen) put("chosen", true)
            j.reason?.let { put("reason", it) }
            j.at?.let { put("at", it) }
            put("tries", j.tries)
        })
    }.toString()

    companion object {
        fun decode(json: String?): PrintJobs {
            if (json.isNullOrBlank()) return PrintJobs()
            val o = runCatching { JSONObject(json) }.getOrNull() ?: return PrintJobs()
            val map = mutableMapOf<String, PrintJob>()
            for (fax in o.keys()) {
                val j = o.optJSONObject(fax) ?: continue
                val state = runCatching { PrintJob.State.valueOf(j.optString("state").uppercase()) }.getOrNull() ?: continue
                map[fax] = PrintJob(
                    state = state,
                    printer = j.optString("printer").ifEmpty { null },
                    printerName = j.optString("printerName").ifEmpty { null },
                    held = j.optBoolean("held", false),
                    reason = j.optString("reason").ifEmpty { null },
                    at = if (j.has("at")) j.optLong("at") else null,
                    tries = j.optInt("tries", 0),
                    chosen = j.optBoolean("chosen", false),
                )
            }
            return PrintJobs(map)
        }

        /** From one queue per printer: what waited for a printer that is on waits once. */
        fun migrate(queues: PrintQueues, printers: List<SavedPrinter>): PrintJobs =
            PrintJobs(printers.filter { it.enabled }.flatMap { queues.of(it.address) }.distinct().associateWith { PrintJob() })
    }
}

object PrintOnce {
    enum class Outcome {
        /** Sent whole and, where the printer says so, confirmed. */
        PRINTED,
        /** Sent whole; the printer did not confirm. Not sent again. */
        UNCONFIRMED,
        /** Part was sent: again on the same printer only. */
        RETRY_HERE,
        /** Nothing was sent: again on any printer. */
        RETRY_ANYWHERE,
        /** Nothing was sent and it can never work. */
        GAVE_UP,
    }

    fun outcome(sent: PrintSent, failed: Boolean, permanent: Boolean): Outcome = when {
        !failed -> Outcome.PRINTED
        sent == PrintSent.ALL -> Outcome.UNCONFIRMED
        sent == PrintSent.PART -> Outcome.RETRY_HERE
        permanent -> Outcome.GAVE_UP
        else -> Outcome.RETRY_ANYWHERE
    }

    /** A printer as the ordering sees it. */
    data class Candidate(
        val address: String,
        val bluetooth: Boolean = true,
        /** Connected now (Bluetooth), or answered its last status check (network). */
        val connected: Boolean = true,
        val rssi: Int? = null,
        val isDefault: Boolean = false,
        val lastPrinted: Long? = null,
    )

    /** Printers within this many dB of the strongest are equally near. */
    const val NEAR_BAND = 10

    /**
     * [candidates] (in the order added), nearest first: connected Bluetooth by signal, then
     * network printers that answered, then those not yet connected; ties go to the default,
     * then the last to print, then the first added.
     */
    fun nearest(candidates: List<Candidate>): List<String> {
        val strongest = candidates.filter { it.connected && it.bluetooth }.mapNotNull { it.rssi }.maxOrNull()
        fun group(c: Candidate): Int = when {
            !c.connected -> 4
            !c.bluetooth -> 3
            c.rssi == null || strongest == null -> 2
            strongest - c.rssi <= NEAR_BAND -> 0
            else -> 1
        }
        return candidates.withIndex().sortedWith(
            compareBy<IndexedValue<Candidate>> { group(it.value) }
                .thenBy { if (group(it.value) == 1) -(it.value.rssi ?: Int.MIN_VALUE) else 0 }
                .thenBy { if (it.value.isDefault) 0 else 1 }
                .thenByDescending { it.value.lastPrinted ?: Long.MIN_VALUE }
                .thenBy { it.index },
        ).map { it.value.address }
    }

    /** The printer a waiting job goes to, of those available nearest first: its own when it is held, else the nearest. */
    fun printerFor(job: PrintJob, available: List<String>): String? {
        if (job.state != PrintJob.State.WAITING) return null
        if (job.held && job.printer != null) return available.firstOrNull { job.isOn(it) }
        return available.firstOrNull()
    }

    /**
     * The printer PRINT names under it: the nearest available, else the only one that prints
     * faxes. Null when several do and none is available: the first to be ready takes the fax.
     */
    fun target(available: List<String>, receivers: List<String>): String? = available.firstOrNull() ?: receivers.singleOrNull()

    /** Whether PRINT TO is offered: some printer PRINT alone would not mean. */
    fun offersChoice(printers: Int, receivers: Int): Boolean = printers > 1 || (printers == 1 && receivers == 0)

    /** The next fax [printer] should print: the oldest waiting one that goes to it. [faxes] oldest first. */
    fun next(printer: String, faxes: List<String>, jobs: PrintJobs, available: List<String>): String? =
        faxes.firstOrNull { id -> jobs[id]?.let { BackgroundPrinting.sameAddress(printerFor(it, available), printer) } ?: false }

    /** Milliseconds between the passes over what did not print: 5 s, then 15 s. Same as iOS. */
    val RETRY_MS = listOf(5_000L, 15_000L)

    /** The line under a fax on the roll; null with no job. */
    fun line(job: PrintJob?, now: Long = System.currentTimeMillis(), zone: TimeZone = TimeZone.getDefault(), hours24: Boolean = false): String? {
        job ?: return null
        val name = (job.printerName ?: "PRINTER").uppercase()
        return when (job.state) {
            PrintJob.State.WAITING -> when {
                job.held && job.chosen -> "NOT PRINTED ON $name: ${job.reason ?: "PRINTER ERROR"}. WILL RETRY"
                job.held -> "CUT SHORT ON $name. WILL RETRY"
                job.reason != null -> "NOT PRINTED: ${job.reason}. WILL RETRY"
                else -> "WAITING FOR PRINTER"
            }
            PrintJob.State.PRINTING -> "PRINTING ON $name"
            PrintJob.State.PRINTED -> "PRINTED ON $name ${time(job.at, now, zone, hours24)}".trim()
            PrintJob.State.UNCONFIRMED -> "SENT TO $name ${time(job.at, now, zone, hours24)}".trim() + ". NOT CONFIRMED"
            PrintJob.State.FAILED -> "NOT PRINTED: ${job.reason ?: "PRINTER ERROR"}"
        }
    }

    fun time(at: Long?, now: Long, zone: TimeZone, hours24: Boolean): String {
        at ?: return ""
        fun day(t: Long) = Calendar.getInstance(zone).apply { timeInMillis = t }.let { it.get(Calendar.YEAR) * 1000 + it.get(Calendar.DAY_OF_YEAR) }
        val clock = if (hours24) "H:mm" else "h:mm a"
        val f = SimpleDateFormat(if (day(at) == day(now)) clock else "MMM d $clock", Locale.US)
        f.timeZone = zone
        return f.format(Date(at)).uppercase().replace('\u202F', ' ')
    }

    /** A failure, short, for the status line: from the printer's own words. */
    fun reason(message: String?): String {
        val m = message.orEmpty().lowercase()
        return when {
            "bluetooth is off" in m || "no bluetooth" in m -> "BLUETOOTH OFF"
            "not allowed" in m -> "BLUETOOTH NOT ALLOWED"
            "local network" in m -> "LOCAL NETWORK NOT ALLOWED"
            "lost the printer" in m -> "DISCONNECTED"
            "paper" in m || "lid" in m || "offline" in m -> "NO PAPER OR LID OPEN"
            "did not say" in m -> "NO ANSWER"
            "no image" in m || "unreadable" in m -> "FAX UNREADABLE"
            "not a receipt printer" in m -> "NOT A RECEIPT PRINTER"
            "no printer at" in m || "not an address" in m -> "NOT ON NETWORK"
            "connect" in m || "timed out" in m || "timeout" in m -> "NOT CONNECTED"
            else -> "PRINTER ERROR"
        }
    }
}
