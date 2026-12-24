package com.artifact.facsimile

/**
 * The decisions behind printing with the app closed, kept free of Android so
 * they can be tested: which association is the saved printer's, which are left
 * over from another printer, when a poll should wake the printer, and how
 * often the printer appearing may start a print; and for push, when to poll
 * before printing and what the notification says.
 * docs/plans/2026-12-12-background-printing.md (Android section) and
 * docs/plans/2026-12-14-push.md have the design.
 */
internal object BackgroundPrinting {
    /** One companion association: its id (-1 before Android 13, which gives none) and its Bluetooth address. */
    data class Association(val id: Int, val address: String?)

    /** Bluetooth addresses compare without regard to case: `MacAddress.toString()` is lower case, the adapter's upper. */
    fun sameAddress(a: String?, b: String?): Boolean =
        !a.isNullOrBlank() && !b.isNullOrBlank() && a.trim().equals(b.trim(), ignoreCase = true)

    /** The association for [address], if there is one. */
    fun associationFor(address: String?, associations: List<Association>): Association? =
        associations.firstOrNull { sameAddress(it.address, address) }

    /** Associations that are not [address]'s: left from a printer forgotten or replaced. All of them when [address] is null. */
    fun stale(address: String?, associations: List<Association>): List<Association> =
        associations.filterNot { sameAddress(it.address, address) }

    /**
     * After a background poll: wake the printer only when the poll brought
     * faxes and they wait for a printer. Faxes left unprinted from before
     * wait for the printer to appear rather than a connection attempt every
     * 15 minutes to a printer that is most likely off.
     */
    fun shouldPrintAfterPoll(received: Int, hasPrinter: Boolean, waiting: Int): Boolean =
        received > 0 && hasPrinter && waiting > 0

    /** The printer that is on among [printers] at the address that appeared, if any. */
    fun appeared(address: String?, printers: List<SavedPrinter>): SavedPrinter? =
        printers.firstOrNull { it.enabled && sameAddress(it.address, address) }

    /**
     * When a printer appears: wake for it if it is an added printer and something waits for it,
     * or, with [pollFirst], something may still be on the server: the poll before printing
     * fetches it.
     */
    fun shouldPrintOnAppear(appeared: String?, saved: String?, waiting: Int, pollFirst: Boolean = false): Boolean =
        sameAddress(appeared, saved) && (waiting > 0 || pollFirst)

    /** How many transmissions a poll before printing, or a push, fetches at most. */
    const val CATCH_UP = 5

    /**
     * When a printer connects or appears: poll the server once before printing, so a fax still
     * there prints with those already on the phone. Not without a claimed machine, and not while
     * the long poll runs (the app is in the foreground), which brings each fax as it comes.
     * docs/plans/2026-12-14-push.md, decision 11.
     */
    fun shouldPollBeforePrint(claimed: Boolean, longPolling: Boolean): Boolean = claimed && !longPolling

    /** A data message from the server about a fax: `{ "kind": "fax" }`. Any other is ignored. */
    fun isFaxPush(data: Map<String, String>): Boolean = data["kind"] == "fax"

    /** A notification for faxes a push brought: only when some came and the app is not in the foreground. */
    fun shouldNotify(received: Int, foreground: Boolean): Boolean = received > 0 && !foreground

    /** What turning NOTIFICATIONS on takes. */
    enum class Step { NONE, ASK, OPEN_SETTINGS }

    /** Turned [on]: nothing when [allowed], the system's question while it [canAsk], else its settings. */
    fun turningOn(on: Boolean, allowed: Boolean, canAsk: Boolean): Step = when {
        !on || allowed -> Step.NONE
        canAsk -> Step.ASK
        else -> Step.OPEN_SETTINGS
    }

    /**
     * Of the faxes a run received, those the notification should name: the ones not printed. With
     * a printer on, a fax is printed once no printer has it waiting; with none, nothing printed.
     */
    fun unprinted(received: List<String>, waiting: Set<String>, hasPrinter: Boolean): List<String> =
        if (hasPrinter) received.filter { it in waiting } else received

    /** Whether a notification that names [named] still has a fax to wait for; when not, it goes. */
    fun stillUnprinted(named: Set<String>, waiting: Set<String>, hasPrinter: Boolean): Boolean =
        named.isNotEmpty() && (!hasPrinter || named.any { it in waiting })

    /**
     * The notification's text for the faxes that came, oldest first: who sent the newest (its
     * handle, else its name or number), or how many came when several did.
     */
    fun notificationBody(senders: List<Party?>): String? {
        if (senders.isEmpty()) return null
        if (senders.size > 1) return "${senders.size} FAXES"
        val from = senders.last()
        val who = from?.handle?.let { "~$it" } ?: from?.name?.takeIf { it.isNotBlank() } ?: from?.number?.takeIf { it.isNotBlank() }
        return who?.let { "FROM ${it.trim().uppercase()}" } ?: "1 FAX"
    }

    /** The Printer page's line for background printing. */
    fun label(supported: Boolean, associated: Boolean): String = when {
        !supported -> "NOT ON THIS PHONE"
        associated -> "ON"
        else -> "OFF"
    }
}

/**
 * Lets one appearance through per [windowMs]. A printer that comes and goes
 * at the edge of range, or stops advertising while it prints and starts
 * again after, reports itself again and again.
 */
internal class AppearGate(private val windowMs: Long) {
    private var last: Long? = null

    @Synchronized
    fun admit(now: Long): Boolean {
        val l = last
        if (l != null && now - l in 0 until windowMs) return false
        last = now
        return true
    }
}
