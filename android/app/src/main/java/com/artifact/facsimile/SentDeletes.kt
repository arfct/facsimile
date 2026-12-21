package com.artifact.facsimile

import org.json.JSONArray
import org.json.JSONObject

/**
 * The sent faxes deleted on this phone that the server must delete too
 * (docs/plans/2026-12-21-print-and-delete.md, decisions 5 and 7). Pure, for the tests; the
 * `sent-deletes` preferences keep it, so a delete made offline is made again, as receipt
 * reports are, until the server answers `200` or `404` or the hold is over.
 */
data class SentDeletes(val pending: List<Pending> = emptyList()) {
    data class Pending(val id: String, val sentAt: Long)

    /** [fax] deleted on the phone: kept to delete on the server when it asks. */
    fun deleting(fax: SentFax, now: Long = System.currentTimeMillis()): SentDeletes {
        if (!asksServer(fax, now) || pending.any { it.id == fax.id }) return this
        return SentDeletes(pending + Pending(fax.id, fax.sentAt))
    }

    /** The server answered `200` or `404`: done. */
    fun answered(id: String): SentDeletes = SentDeletes(pending.filter { it.id != id })

    /** Drops those sent more than the hold (and the expiry's slack) ago: the server has nothing left of them. */
    fun pruned(now: Long = System.currentTimeMillis()): SentDeletes {
        val kept = pending.filter { now - it.sentAt < SentStatus.HOLD_MS + SentStatus.SLACK_MS }
        return if (kept.size == pending.size) this else SentDeletes(kept)
    }

    fun encode(): String = JSONArray().apply {
        pending.forEach { put(JSONObject().put("id", it.id).put("sentAt", it.sentAt)) }
    }.toString()

    companion object {
        /**
         * Whether deleting [fax] asks the server: a recipient not final (the server may still send
         * it), or within the hold (its receipts are still there). Past the hold the server has
         * expired the fax.
         */
        fun asksServer(fax: SentFax, now: Long = System.currentTimeMillis()): Boolean {
            val age = now - fax.sentAt
            if (!fax.isDelivered) return age < SentStatus.HOLD_MS + SentStatus.SLACK_MS
            return age < SentStatus.HOLD_MS
        }

        fun decode(json: String?): SentDeletes = runCatching {
            val a = JSONArray(json ?: return SentDeletes())
            SentDeletes((0 until a.length()).map { i -> a.getJSONObject(i).let { Pending(it.getString("id"), it.getLong("sentAt")) } })
        }.getOrDefault(SentDeletes())
    }
}
