package com.artifact.facsimile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.companion.AssociationInfo
import android.companion.CompanionDeviceService
import android.companion.DevicePresenceEvent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import android.os.SystemClock
import androidx.annotation.RequiresApi
import androidx.work.ForegroundInfo
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Woken by the system when an associated printer comes into range (see
 * [PrinterCompanion]). Starts [PrintService] when faxes are waiting for it.
 */
class PrinterCompanionService : CompanionDeviceService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    // Android 12.
    @Deprecated("Android 12 only")
    override fun onDeviceAppeared(address: String) = appeared(address)

    // Android 13 to 15.
    @RequiresApi(33)
    override fun onDeviceAppeared(associationInfo: AssociationInfo) = appeared(associationInfo.deviceMacAddress?.toString())

    // Android 16, observing by association id.
    @RequiresApi(36)
    override fun onDevicePresenceEvent(event: DevicePresenceEvent) {
        when (event.event) {
            DevicePresenceEvent.EVENT_BLE_APPEARED, DevicePresenceEvent.EVENT_BT_CONNECTED ->
                appeared(PrinterCompanion.get(this).addressFor(event.associationId))
            else -> Unit
        }
    }

    private fun appeared(address: String?) {
        val printer = Printer.get(this)
        val machine = Machine.get(this)
        val saved = BackgroundPrinting.appeared(address, printer.printers.value)
        val waiting = saved?.let { printer.waitingFor(it.address) } ?: 0
        // The service polls the server first (decision 11), so it may start with nothing waiting yet.
        val pollFirst = BackgroundPrinting.shouldPollBeforePrint(!machine.needsSetup, machine.isPolling)
        logInfo(Tag.PRINTER, "Printer appeared: $address, $waiting waiting${if (pollFirst) ", polling first" else ""}")
        if (!BackgroundPrinting.shouldPrintOnAppear(address, saved?.address, waiting, pollFirst)) return
        val gate = synchronized(gates) { gates.getOrPut(saved!!.address.uppercase()) { AppearGate(60_000) } }
        if (!gate.admit(SystemClock.elapsedRealtime())) return
        if (!PrintService.start(this)) {
            // No foreground service allowed: print while the system holds this service bound.
            scope.launch { Printer.get(this@PrinterCompanionService).printWaiting(close = true) }
        }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    companion object {
        /** One gate per printer: one printer coming and going does not hold another back. */
        private val gates = mutableMapOf<String, AppearGate>()
    }
}

/**
 * A short foreground service, type connectedDevice: polls the server for what
 * is still there (unless the app is in the foreground), connects to each
 * printer with faxes waiting, prints them (the printers at once), disconnects
 * and stops. Started from the background when the printer appears, which a
 * companion app may, or by a high-priority push, after which it also posts
 * the INCOMING FAX notification. docs/plans/2026-12-14-push.md, decisions 9
 * and 11.
 */
class PrintService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var job: Job? = null
    /** A start came while a run was going: run once more, as it may have come for a fax the run missed. */
    private var again = false
    /** Some start was a push: post the notification for what came, once the printing is done. */
    private var notify = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            startForeground(PrintNotification.ID, PrintNotification.build(this), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } catch (e: Exception) {
            logError(Tag.PRINTER, "Print service could not go to the foreground: ${e.message}")
            if (intent?.getBooleanExtra(EXTRA_PUSH, false) == true) PollWorker.runNow(this)
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent?.getBooleanExtra(EXTRA_PUSH, false) == true) notify = true
        again = true
        if (job?.isActive != true) {
            job = scope.launch {
                val received = mutableListOf<SavedFax>()
                try {
                    withTimeoutOrNull(TIMEOUT_MS) {
                        while (again) {
                            again = false
                            received += catchUp()
                            val ok = Printer.get(this@PrintService).printWaiting(close = true, pollFirst = false)
                            logInfo(Tag.PRINTER, "Background print ${if (ok) "done" else "left faxes waiting"}")
                        }
                    } ?: logInfo(Tag.PRINTER, "Background print timed out")
                } finally {
                    if (notify) FaxNotifications.post(this@PrintService, received)
                    notify = false
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    FaxProgressNotifications.repostEnded(this@PrintService)
                    stopSelf()
                }
            }
        }
        return START_NOT_STICKY
    }

    /** The poll before printing; nothing when the app's long poll runs. A failed poll still prints what waits. */
    private suspend fun catchUp(): List<SavedFax> {
        val machine = Machine.get(this)
        if (!BackgroundPrinting.shouldPollBeforePrint(!machine.needsSetup, machine.isPolling)) return emptyList()
        return try {
            machine.catchUp()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.MACHINE, "Poll before printing failed: ${e.message}")
            emptyList()
        }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    companion object {
        private const val TIMEOUT_MS = 3 * 60_000L
        private const val EXTRA_PUSH = "push"

        /**
         * Starts the service if it can print now; with [push], it posts the notification after.
         * Returns false when it did not start.
         */
        fun start(context: Context, push: Boolean = false): Boolean {
            val printer = Printer.get(context)
            // startForeground must follow; check now what would make it fail.
            if (!printer.hasEnabled || !printer.hasPermission() || !printer.isBluetoothOn) return false
            val intent = Intent(context, PrintService::class.java).putExtra(EXTRA_PUSH, push)
            return runCatching { context.startForegroundService(intent) }
                .onFailure { logError(Tag.PRINTER, "Print service not started: ${it.message}") }
                .isSuccess
        }
    }
}

/** The notification a background print shows while it runs. */
object PrintNotification {
    const val ID = 4201
    private const val CHANNEL = "printing"

    fun build(context: Context): Notification {
        // The print under way, when there is one (live-activities plan, decision 7).
        FaxProgressNotifications.currentPrint(context)?.let { return it }
        val manager = context.getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(CHANNEL) == null) {
            manager.createNotificationChannel(NotificationChannel(CHANNEL, "PRINTING", NotificationManager.IMPORTANCE_LOW))
        }
        val open = PendingIntent.getActivity(
            context, 0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle("PRINTING FAXES")
            .setContentText(Printer.get(context).printers.value.filter { it.enabled }.let { on ->
                if (on.size == 1) "ON ${on[0].name.uppercase()}" else "ON ${on.size} PRINTERS"
            })
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }

    fun foregroundInfo(context: Context): ForegroundInfo =
        ForegroundInfo(ID, build(context), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
}
