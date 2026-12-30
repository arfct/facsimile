package com.artifact.facsimile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.Icon
import android.os.Build

/**
 * The ongoing notification while a fax sends or prints, Android's form of the iOS Live Activity
 * (docs/plans/2026-12-20-live-activities.md). On Android 16 it is a Live Update: ProgressStyle,
 * asked to be promoted, with a short word for the status bar chip. Below, an ongoing notification
 * with a progress bar. The print one is [PrintNotification]'s: the print service's foreground
 * notification shows the print as it goes (decision 7).
 */
object FaxProgressNotifications {
    const val SEND_ID = 4202
    private const val SEND_CHANNEL = "sending"
    private const val PRINT_CHANNEL = "printing"

    /** The print notification shown, by fax ID. One at a time, as [PrintNotification.ID] is one. */
    private data class Shown(val id: String, val party: String, val state: FaxProgress.State, val ended: Boolean)

    private var shown: Shown? = null
    private val lock = Any()

    // MARK: Sending

    fun sending(context: Context, party: String) =
        post(context, SEND_ID, SEND_CHANNEL, FaxProgress.Kind.SEND, party, FaxProgress.dialing())

    fun sendEnded(context: Context, party: String, state: FaxProgress.State) =
        post(context, SEND_ID, SEND_CHANNEL, FaxProgress.Kind.SEND, party, state)

    // MARK: Printing

    /** Brings the print notification in line with the jobs (decision 2). */
    fun syncPrints(context: Context, jobs: PrintJobs, faxes: List<SavedFax>) {
        val post = synchronized(lock) {
            var out: Shown? = null
            var cancel = false
            shown?.takeIf { !it.ended }?.let { cur ->
                when (val c = FaxProgress.change(jobs[cur.id], cur.state)) {
                    FaxProgress.Change.None -> Unit
                    is FaxProgress.Change.Update -> out = cur.copy(state = c.state)
                    is FaxProgress.Change.End -> out = cur.copy(state = c.state, ended = true)
                    FaxProgress.Change.EndNow -> cancel = true
                    is FaxProgress.Change.Start -> Unit
                }
            }
            if (cancel) shown = null
            out?.let { shown = it }
            // A print under way that is not the one shown takes the notification.
            val now = shown
            if (now == null || now.ended) {
                jobs.jobs.entries.firstOrNull { it.value.state == PrintJob.State.PRINTING && it.key != now?.id }?.let { (id, job) ->
                    val fax = faxes.firstOrNull { it.id == id }
                    val c = FaxProgress.change(job, null) as? FaxProgress.Change.Start
                    if (c != null) out = Shown(id, FaxProgress.from(fax?.from?.name, fax?.from?.number), c.state, false).also { shown = it }
                }
            }
            if (cancel && out == null) Shown("", "", FaxProgress.dialing(), true) else out
        }
        post ?: return
        if (post.id.isEmpty()) {
            context.getSystemService(NotificationManager::class.java).cancel(PrintNotification.ID)
            return
        }
        post(context, PrintNotification.ID, PRINT_CHANNEL, FaxProgress.Kind.PRINT, post.party, post.state)
    }

    /** The print notification for the print service's foreground start: the print shown, if open. */
    fun currentPrint(context: Context): Notification? {
        val s = synchronized(lock) { shown }?.takeIf { !it.ended } ?: return null
        return build(context, PRINT_CHANNEL, FaxProgress.Kind.PRINT, s.party, s.state)
    }

    /** After the print service took its notification away: the last print's end, again, so it stays its time. */
    fun repostEnded(context: Context) {
        val s = synchronized(lock) { shown }?.takeIf { it.ended } ?: return
        post(context, PrintNotification.ID, PRINT_CHANNEL, FaxProgress.Kind.PRINT, s.party, s.state)
    }

    // MARK: Building

    private fun post(context: Context, id: Int, channel: String, kind: FaxProgress.Kind, party: String, state: FaxProgress.State) {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        runCatching { manager.notify(id, build(context, channel, kind, party, state)) }
            .onFailure { logError(Tag.PRINTER, "No progress notification: ${it.message}") }
    }

    fun channel(context: Context, channel: String) {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(channel) == null) {
            val name = if (channel == SEND_CHANNEL) "SENDING" else "PRINTING"
            manager.createNotificationChannel(NotificationChannel(channel, name, NotificationManager.IMPORTANCE_LOW))
        }
    }

    fun build(context: Context, channel: String, kind: FaxProgress.Kind, party: String, state: FaxProgress.State): Notification {
        channel(context, channel)
        val open = PendingIntent.getActivity(
            context, 0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val open_ = FaxProgress.isOpen(state.phase)
        val steps = FaxProgress.steps(kind)
        val text = listOf(party, state.status).filter { it.isNotEmpty() }.joinToString("\n")
        val b = Notification.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(FaxProgress.label(kind, state.phase))
            .setContentText(if (party.isEmpty()) state.status else party)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setContentIntent(open)
            .setOngoing(open_)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(if (kind == FaxProgress.Kind.SEND) Notification.CATEGORY_PROGRESS else Notification.CATEGORY_STATUS)
        FaxProgress.shownFor(state.phase)?.let { b.setTimeoutAfter(it) }
        if (Build.VERSION.SDK_INT >= 36) {
            // A Live Update: segments as the iOS steps, the short word as the status bar chip.
            // The sheet is in one fax machine or the other, or on the bar between them.
            val sheet = FaxProgress.sheet(state.phase)
            val style = Notification.ProgressStyle()
                .setStyledByProgress(false)
                .setProgressSegments((1..steps).map { n ->
                    Notification.ProgressStyle.Segment(1).setColor(if (n <= state.step) tint(state.phase) else Color.argb(64, 128, 128, 128))
                })
                .setProgress(state.step)
                .setProgressStartIcon(icon(context, if (sheet == FaxProgress.Sheet.FROM) R.drawable.ic_progress_fax_from_paper else R.drawable.ic_progress_fax_from))
                .setProgressEndIcon(icon(context, if (sheet == FaxProgress.Sheet.TO) R.drawable.ic_progress_fax_to_paper else R.drawable.ic_progress_fax_to))
            if (sheet == FaxProgress.Sheet.BETWEEN) style.setProgressTrackerIcon(icon(context, R.drawable.ic_progress_sheet))
            b.setStyle(style)
                .setContentText(text.replace("\n", ". "))
                .setShortCriticalText(FaxProgress.short(state.phase))
            // Added in 36.1: a phone on 36.0 has no such method, and shows the progress without the chip.
            if (Build.VERSION.SDK_INT_FULL >= Build.VERSION_CODES_FULL.BAKLAVA_1) b.setRequestPromotedOngoing(open_)
        } else if (open_) {
            b.setProgress(steps, state.step, false)
        }
        return b.build()
    }

    private fun icon(context: Context, id: Int): Icon = Icon.createWithResource(context, id)

    private fun tint(phase: FaxProgress.Phase): Int = when (phase) {
        FaxProgress.Phase.FAILED -> Color.RED
        FaxProgress.Phase.UNCONFIRMED -> Color.rgb(255, 149, 0)
        FaxProgress.Phase.SENT, FaxProgress.Phase.PRINTED -> Color.rgb(52, 199, 89)
        // iOS draws open steps white on its dark Lock Screen card; the shade may be light, so blue.
        else -> Color.rgb(0, 122, 255)
    }
}
