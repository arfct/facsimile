package com.artifact.facsimile

import org.json.JSONArray
import org.json.JSONObject

/**
 * What this machine tells the senders of the faxes it received: VIEWED and PRINTED
 * (docs/plans/2026-12-20-viewed-printed.md, decisions 2, 3, 5 and 9). Pure, for the tests;
 * the `receipts` preferences keep it, so a report that fails is sent again when the app
 * next comes to the front.
 */
data class ReceiptOutbox(
    /** Received from the server, not MYSELF: when it came, and whether the server has its confirmation. */
    val received: Map<String, Received> = emptyMap(),
    /** Recorded here, not yet answered `204` or `404`. */
    val pending: List<Report> = emptyList(),
    /** Reported, or given up: never again. */
    val done: Map<String, Set<Event>> = emptyMap(),
) {
    enum class Event(val wire: String) { VIEWED("viewed"), PRINTED("printed") }

    data class Received(val at: Long, val confirmed: Boolean = false)

    data class Report(val transmission: String, val event: Event)

    fun receivedFax(tid: String, now: Long = System.currentTimeMillis()): ReceiptOutbox =
        if (tid in received) this else copy(received = received + (tid to Received(now)))

    fun confirmed(tid: String): ReceiptOutbox {
        val r = received[tid] ?: return this
        return if (r.confirmed) this else copy(received = received + (tid to r.copy(confirmed = true)))
    }

    /** Records [event] for a received fax, once. Off, a fax not received from the server, or reported: unchanged. */
    fun record(tid: String, event: Event, enabled: Boolean): ReceiptOutbox {
        val report = Report(tid, event)
        if (!enabled || tid !in received || event in done[tid].orEmpty() || report in pending) return this
        return copy(pending = pending + report)
    }

    /** The reports to send now: those whose fax the server has confirmed. */
    val sendable: List<Report> get() = pending.filter { received[it.transmission]?.confirmed == true }

    /** A report answered `204` or `404`: not sent again. */
    fun answered(report: Report): ReceiptOutbox = copy(
        pending = pending - report,
        done = done + (report.transmission to (done[report.transmission].orEmpty() + report.event)),
    )

    /** The fax deleted from the roll: a report still waiting for it is dropped (print-and-delete plan, decision 4). */
    fun deleted(tid: String): ReceiptOutbox =
        if (pending.none { it.transmission == tid }) this else copy(pending = pending.filter { it.transmission != tid })

    /** RECEIPTS turned off: what waits is not sent. */
    fun cleared(): ReceiptOutbox = copy(pending = emptyList())

    /** Forgets faxes received more than the hold ago: the server has no receipt left for them. */
    fun pruned(now: Long = System.currentTimeMillis()): ReceiptOutbox {
        val old = received.filterValues { now - it.at >= SentStatus.HOLD_MS }.keys
        if (old.isEmpty()) return this
        return ReceiptOutbox(received - old, pending.filter { it.transmission !in old }, done - old)
    }

    fun encode(): String = JSONObject().apply {
        put("received", JSONObject().apply {
            received.forEach { (k, v) -> put(k, JSONObject().put("at", v.at).put("confirmed", v.confirmed)) }
        })
        put("pending", JSONArray().apply { pending.forEach { put(JSONObject().put("t", it.transmission).put("e", it.event.wire)) } })
        put("done", JSONObject().apply { done.forEach { (k, v) -> put(k, JSONArray(v.map { it.wire })) } })
    }.toString()

    companion object {
        fun event(wire: String?): Event? = Event.entries.firstOrNull { it.wire == wire }

        fun decode(json: String?): ReceiptOutbox = runCatching {
            val o = JSONObject(json ?: return ReceiptOutbox())
            val rec = o.optJSONObject("received") ?: JSONObject()
            val pend = o.optJSONArray("pending") ?: JSONArray()
            val dn = o.optJSONObject("done") ?: JSONObject()
            ReceiptOutbox(
                received = rec.keys().asSequence().associateWith { k ->
                    rec.getJSONObject(k).let { Received(it.getLong("at"), it.optBoolean("confirmed")) }
                },
                pending = (0 until pend.length()).mapNotNull { i ->
                    val p = pend.getJSONObject(i)
                    event(p.optString("e"))?.let { Report(p.getString("t"), it) }
                },
                done = dn.keys().asSequence().associateWith { k ->
                    dn.getJSONArray(k).let { a -> (0 until a.length()).mapNotNull { event(a.getString(it)) }.toSet() }
                },
            )
        }.getOrDefault(ReceiptOutbox())

        /**
         * The faxes whose print job just ended printed. One the printer was asked about and did not confirm reports
         * nothing, nor does a failed one (docs/plans/2026-12-29-fax-states.md).
         */
        fun newlyPrinted(old: PrintJobs, new: PrintJobs): List<String> {
            fun printed(j: PrintJob?) = j?.state == PrintJob.State.PRINTED
            return new.jobs.keys.filter { printed(new.jobs[it]) && !printed(old.jobs[it]) }.sorted()
        }
    }
}

/** The status a SENT line gives: DELIVERED, or PRINTED and SEEN with the time as the print lines give it. */
object ReceiptLine {
    fun status(r: SentRecipient, now: Long = System.currentTimeMillis(), zone: java.util.TimeZone = java.util.TimeZone.getDefault(), hours24: Boolean = false): String {
        val at = r.statusTime ?: return r.status.label
        return "${r.status.label} ${PrintOnce.time(at, now, zone, hours24)}"
    }
}
