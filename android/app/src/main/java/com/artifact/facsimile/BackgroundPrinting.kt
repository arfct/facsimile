package com.artifact.facsimile

/**
 * The decisions behind printing with the app closed, kept free of Android so
 * they can be tested: which association is the saved printer's, which are left
 * over from another printer, when a poll should wake the printer, and how
 * often the printer appearing may start a print.
 * docs/plans/2026-12-12-background-printing.md (Android section) has the design.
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

    /** When a printer appears: print if it is an added printer and something waits for it. */
    fun shouldPrintOnAppear(appeared: String?, saved: String?, waiting: Int): Boolean =
        sameAddress(appeared, saved) && waiting > 0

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
