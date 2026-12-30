package com.artifact.facsimile

// A fax sending or printing, as an ongoing notification: the rules, free of Android so they can
// be tested. docs/plans/2026-12-20-live-activities.md. Same as ios/Shared/FaxActivity.swift.

object FaxProgress {
    enum class Kind { SEND, PRINT }

    enum class Phase { DIALING, WAITING, PRINTING, SENT, PRINTED, UNCONFIRMED, FAILED }

    /** [status] is the line under the label; [step] how far it got, 1 to [steps]. */
    data class State(val phase: Phase, val status: String, val step: Int)

    /** An open notification reads as stale this long after its last update (decision 5). */
    const val STALE_AFTER_MS = 10 * 60_000L
    /** A sent or printed one stays this long. */
    const val SUCCESS_SHOWN_MS = 60_000L
    /** A failed or unconfirmed one stays this long with its failure. */
    const val FAILURE_SHOWN_MS = 15 * 60_000L

    fun steps(kind: Kind): Int = if (kind == Kind.SEND) 2 else 3

    fun isOpen(phase: Phase): Boolean = phase == Phase.DIALING || phase == Phase.WAITING || phase == Phase.PRINTING

    fun isFailure(phase: Phase): Boolean = phase == Phase.FAILED || phase == Phase.UNCONFIRMED

    /** Where the sheet is drawn on the progress bar: in a fax machine at either end, or between them. */
    enum class Sheet { FROM, BETWEEN, TO }

    /** A fax that failed is still in the first machine; one not confirmed has not reached the second. */
    fun sheet(phase: Phase): Sheet = when (phase) {
        Phase.WAITING, Phase.FAILED -> Sheet.FROM
        Phase.DIALING, Phase.PRINTING, Phase.UNCONFIRMED -> Sheet.BETWEEN
        Phase.SENT, Phase.PRINTED -> Sheet.TO
    }

    fun label(kind: Kind, phase: Phase): String = when (kind) {
        Kind.SEND -> when (phase) {
            Phase.SENT -> "FAX SENT"
            Phase.FAILED -> "FAX NOT SENT"
            else -> "TRANSMITTING FAX"
        }
        Kind.PRINT -> when (phase) {
            Phase.WAITING, Phase.DIALING -> "INCOMING FAX"
            Phase.PRINTING -> "PRINTING FAX"
            Phase.PRINTED, Phase.SENT -> "FAX PRINTED"
            Phase.UNCONFIRMED -> "FAX SENT TO PRINTER"
            Phase.FAILED -> "FAX NOT PRINTED"
        }
    }

    /** The short word for the status bar chip, as the compact Dynamic Island: TRANSMITTING does not fit. */
    fun short(phase: Phase): String = when (phase) {
        Phase.DIALING -> "SENDING"
        Phase.WAITING -> "WAITING"
        Phase.PRINTING -> "PRINTING"
        Phase.SENT, Phase.UNCONFIRMED -> "SENT"
        Phase.PRINTED -> "PRINTED"
        Phase.FAILED -> "FAILED"
    }

    /** How long an ended notification stays; null while open (it goes stale instead). */
    fun shownFor(phase: Phase): Long? = when {
        isOpen(phase) -> null
        isFailure(phase) -> FAILURE_SHOWN_MS
        else -> SUCCESS_SHOWN_MS
    }

    fun shownStatus(state: State, stale: Boolean): String =
        if (stale && isOpen(state.phase)) "NOT HEARD FROM. ${state.status}" else state.status

    fun dialing() = State(Phase.DIALING, "TRANSMITTING", 1)
    fun sent(ref: String?) = State(Phase.SENT, if (ref.isNullOrEmpty()) "SENT" else "SENT. REF $ref", 2)
    fun sendFailed(message: String) = State(Phase.FAILED, message, 1)

    fun to(name: String) = "TO ${name.uppercase()}"

    /** `FROM` the sender's name, else their number, else nothing. Never the handle, which names no one to a reader. */
    fun from(name: String?, number: String?): String {
        val who = name?.trim()?.ifEmpty { null } ?: number?.trim()?.ifEmpty { null } ?: return ""
        return "FROM ${who.uppercase()}"
    }

    /** The print notification's state for a fax's job: the roll's print line, without the time. */
    fun state(job: PrintJob): State {
        val name = (job.printerName ?: "PRINTER").uppercase()
        return when (job.state) {
            PrintJob.State.WAITING -> State(Phase.WAITING, PrintOnce.line(job) ?: "WAITING FOR PRINTER", 1)
            PrintJob.State.PRINTING -> State(Phase.PRINTING, "PRINTING ON $name", 2)
            PrintJob.State.PRINTED -> State(Phase.PRINTED, "PRINTED ON $name", 3)
            PrintJob.State.UNCONFIRMED -> State(Phase.UNCONFIRMED, "SENT TO $name. NOT CONFIRMED", 3)
            PrintJob.State.FAILED -> State(Phase.FAILED, "NOT PRINTED: ${job.reason ?: "PRINTER ERROR"}", if (job.tries > 0) 2 else 1)
        }
    }

    sealed interface Change {
        data object None : Change
        data class Start(val state: State) : Change
        data class Update(val state: State) : Change
        data class End(val state: State) : Change
        /** On the roll with no job: nothing prints it. */
        data object EndNow : Change
    }

    /** What to do with a fax's print notification; [current] is the shown state, null with none. */
    fun change(job: PrintJob?, current: State?): Change {
        if (job == null) return if (current == null) Change.None else Change.EndNow
        val next = state(job)
        if (job.isOpen) {
            if (current != null) return if (current == next) Change.None else Change.Update(next)
            return if (job.state == PrintJob.State.PRINTING) Change.Start(next) else Change.None
        }
        return if (current == null) Change.None else Change.End(next)
    }
}
