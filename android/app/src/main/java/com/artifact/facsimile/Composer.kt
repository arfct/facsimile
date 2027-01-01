package com.artifact.facsimile

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * What is written, attached and drawn in one FAX view, and its send, as iOS's Composer. It outlives
 * the view: a fax sent from the app goes on sending with the view closed ([Machine.send]), one not
 * sent opens again as it was, and a turn of the phone loses nothing.
 */
class Composer(
    context: Context,
    private val machine: Machine,
    val content: SharedContent = SharedContent(),
    initialTo: String? = null,
    initial: Recipient? = null,
    val attached: AttachedFax? = null,
) {
    private val app = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    // A debug build opens on the form, RE and message of the launch extras (DebugHooks.Compose).
    private val debug = if (BuildConfig.DEBUG) DebugHooks.Compose else null

    var recipient by mutableStateOf(
        if (attached != null) attached.to
        else initial ?: debug?.to ?: machine.store.recentRecipients().let { recents ->
            initialTo?.let { to ->
                recents.firstOrNull { it.number == to } ?: machine.people.value.firstOrNull { it.recipient.number == to }?.recipient ?: Recipient(null, to)
            } ?: recents.firstOrNull()
        },
    )

    /** The device MYSELF prints on (docs/plans/2026-12-19-print-to-myself.md, Decision 2). */
    var target by mutableStateOf<SelfTarget?>(null)

    /** The form sent. A cover starts on the first form that is one. */
    var form by mutableStateOf(debug?.form ?: (if (attached != null) FaxForm.all.firstOrNull { it != FaxForm.NONE } else null) ?: FaxForm.NONE)

    /** Whether the attached fax has a cover: off at first. */
    var covered by mutableStateOf(attached != null && debug?.cover == true)
    var re by mutableStateOf(debug?.re.orEmpty())
    var typed by mutableStateOf(debug?.message.orEmpty())

    /** The check boxes ticked, by name. A form sends only the ones it has. */
    var checks by mutableStateOf(emptySet<String>())

    /** What is drawn and stuck on the sheet. */
    val board = MarksBoard()
    var state by mutableStateOf<SendState>(SendState.Editing)
        private set

    var photos by mutableStateOf(
        content.images.take(photoLimit).map { AttachedPhoto(it, crop = DebugHooks.composeCrop(it), dither = DebugHooks.composeDither) },
    )

    /** The most photos the sheet takes: a cover has what the attached fax and its own marks leave. */
    val photoLimit: Int get() = attached?.photosLeft(marked = !board.marks.isEmpty) ?: SharedContent.MAX_PHOTOS

    /** Whether the marks have a place among the fax's photos. */
    val canMark: Boolean get() = attached == null || !board.marks.isEmpty || attached.takesMarks(photos.size)

    /** Whether UNDO has something to take back that still has a place. */
    val canUndo: Boolean get() = board.canUndo && (canMark || board.previous?.isEmpty == true)

    /** A message is typed unless another app shared text or a link. */
    val message: String get() = content.message.ifEmpty { typed }

    /** To MYSELF, or another of the account's addresses: the fax prints the content alone, with no form. */
    val isSelf: Boolean get() = recipient?.let { machine.config.value?.isOwn(it.number) } == true

    /**
     * MYSELF is this machine's claimed number, and goes to the device picked. Another of the
     * account's addresses typed in goes through the server to every machine.
     */
    val isMyself: Boolean get() = recipient != null && recipient?.number == machine.config.value?.number

    /** PRINT on this phone: no server, and the view shows how it went. */
    val printsHere: Boolean get() = isMyself && target?.isLocal == true

    /** Sends, or prints on this phone, with the view open to show the result. */
    fun sendHere() {
        scope.launch {
            send()
            machine.reloadSent()
        }
    }

    /** The view closed for good: a send of its own stops with it. */
    fun close() = scope.cancel()

    /** The fax as it goes out; null for an attached fax's cover with nothing on it. */
    private suspend fun sheet(): Outgoing? {
        val form = if (isSelf) FaxForm.NONE else form
        val images = photos
        val marks = board.marks
        val (re, message, checks) = Triple(re, message, checks)
        return withContext(Dispatchers.Default) {
            val jpegs = images.map { ImageScaler.jpeg(it.image) ?: throw Sender.Failure("PHOTO OVER 2 MB") }
            val layer = MarksLayer.of(marks)?.png()
            if (layer != null && layer.size > ImageScaler.MAX_BYTES) throw Sender.Failure("DRAWING OVER 2 MB")
            val dithers = images.map { it.dither }
            if (attached != null) Outgoing.of(form, re, message, jpegs, dithers, checks, layer)
            else Outgoing.sheet(form, re, message, jpegs, dithers, checks, layer)
        }
    }

    /** Sends the fax, with [state] saying how it goes. Returns what the server answered; null when it was not sent, or printed here. */
    suspend fun send(): ApiClient.Sent? {
        val r = recipient ?: return null
        val config = machine.config.value ?: return null
        val t = target?.takeIf { isMyself }
        board.select(null)
        state = SendState.Sending
        if (t != null && t.isLocal) {
            // Printed here: no server, no line sound, nothing kept in SENT.
            state = try {
                val error = SelfPrint.print(app, config, t, attached?.outgoing(cover()) ?: sheet()!!)
                if (error == null) SendState.Printed else SendState.Failed("NOT PRINTED. ${error.uppercase()}")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                logError(Tag.SHARE, "Self print failed: ${e.message}")
                SendState.Failed("NOT PRINTED. ${(e.message ?: e.javaClass.simpleName).uppercase()}")
            }
            return null
        }
        // The number dialled as it reads; an email address has no number to
        // dial and gets the handshake alone.
        FaxLineSound.send(app, if (r.number.startsWith("+")) PhoneNumber.display(r.number) else "")
        // The ongoing notification while it sends (live-activities plan).
        val party = FaxProgress.to(SentRecipient.display(r.name, r.number))
        FaxProgressNotifications.sending(app, party)
        return try {
            // Another machine of the account picked under MYSELF: it alone receives it.
            val machines = (t as? SelfTarget.Remote)?.let { listOf(it.machineId) }
            val sender = Sender(config, machine.sentStore)
            val sent = if (attached != null) sender.sendAttached(attached, listOf(r.number), listOf(r.name), machines, cover())
            else sender.send(sheet()!!, listOf(r.number), listOf(r.name), machines)
            if (sent.recipients.any { it.status == "404" || it.error == "unclaimed" }) {
                failed(party, unclaimed(r))
                null
            } else {
                machine.remember(r)
                state = SendState.Sent(sent.ref)
                FaxProgressNotifications.sendEnded(app, party, FaxProgress.sent(sent.ref))
                sent
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.SHARE, "Send failed: ${e.message}")
            failed(party, sendFailure(e, r))
            null
        }
    }

    /** The cover over the attached fax; null for none, or for one with nothing on it. */
    private suspend fun cover(): Outgoing? = if (covered) sheet() else null

    private fun failed(party: String, message: String) {
        FaxLineSound.stop()
        state = SendState.Failed(message)
        FaxProgressNotifications.sendEnded(app, party, FaxProgress.sendFailed(message))
    }
}
