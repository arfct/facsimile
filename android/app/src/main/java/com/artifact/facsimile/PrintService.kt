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
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Woken by the system when the associated printer comes into range (see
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
        val saved = Printer.get(this).saved.value?.address
        val waiting = Station.get(this).let { it.reload(); it.faxes.value.count { f -> f.unprinted } }
        logInfo(Tag.PRINTER, "Printer appeared: $address, $waiting waiting")
        if (!BackgroundPrinting.shouldPrintOnAppear(address, saved, waiting)) return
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
        private val gate = AppearGate(60_000)
    }
}

/**
 * A short foreground service, type connectedDevice: connects to the saved
 * printer, prints every fax waiting for it, disconnects and stops. Started
 * from the background when the printer appears; a companion app may.
 */
class PrintService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var job: Job? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            startForeground(PrintNotification.ID, PrintNotification.build(this), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } catch (e: Exception) {
            logError(Tag.PRINTER, "Print service could not go to the foreground: ${e.message}")
            stopSelf()
            return START_NOT_STICKY
        }
        if (job?.isActive != true) {
            job = scope.launch {
                try {
                    val ok = withTimeoutOrNull(TIMEOUT_MS) { Printer.get(this@PrintService).printWaiting(close = true) }
                    logInfo(Tag.PRINTER, "Background print ${if (ok == true) "done" else "left faxes waiting"}")
                } finally {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    companion object {
        private const val TIMEOUT_MS = 3 * 60_000L

        /** Starts the service if it can print now. Returns false when it did not start. */
        fun start(context: Context): Boolean {
            val printer = Printer.get(context)
            // startForeground must follow; check now what would make it fail.
            if (printer.saved.value == null || !printer.hasPermission() || !printer.isBluetoothOn) return false
            return runCatching { context.startForegroundService(Intent(context, PrintService::class.java)) }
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
            .setContentText("ON ${Printer.get(context).saved.value?.name?.uppercase() ?: "THE PRINTER"}")
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }

    fun foregroundInfo(context: Context): ForegroundInfo =
        ForegroundInfo(ID, build(context), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
}
