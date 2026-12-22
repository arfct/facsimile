package com.artifact.facsimile

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import kotlinx.coroutines.CancellationException
import java.util.concurrent.TimeUnit

/**
 * Covers the app being closed: every 15 minutes (WorkManager's shortest
 * period), one short poll, rendering anything that came. Push
 * ([FaxMessagingService]) fetches a fax as it is sent when the build has a
 * Firebase project; this poll stays for a build without one, for a push that
 * does not arrive, and as an expedited one-off run ([runNow]) for a push the
 * print service could not take, which then posts the notification too. What
 * came is printed too when a printer is saved, from a foreground job of type
 * connectedDevice; a fax that does not print stays unprinted and prints when
 * the printer next appears.
 */
class PollWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val machine = Machine.get(applicationContext)
        if (machine.needsSetup) return Result.success()
        if (machine.isPolling) {
            logInfo(Tag.MACHINE, "Worker: the app is polling; nothing to do")
            return Result.success()
        }
        val push = inputData.getBoolean(PUSH, false)
        return try {
            // Drain what is waiting, a few at most.
            val received = machine.catchUp(wait = if (push) 0 else 5)
            logInfo(Tag.MACHINE, "Worker polled${if (push) " for a push" else ""}; ${received.size} faxes")
            printReceived(received.size)
            if (push) FaxNotifications.post(applicationContext, received)
            // The periodic poll also looks for a new renderer package, after
            // the faxes, so it never delays a print.
            if (!push) RendererPackage.check(applicationContext, machine.config.value?.server, "background refresh")
            Result.success()
        } catch (e: Exception) {
            logError(Tag.MACHINE, "Worker poll failed: ${e.message}")
            Result.retry()
        }
    }

    private suspend fun printReceived(received: Int) {
        val printer = Printer.get(applicationContext)
        val machine = Machine.get(applicationContext)
        machine.reload()
        val waiting = printer.waitingCount
        if (!BackgroundPrinting.shouldPrintAfterPoll(received, printer.hasEnabled, waiting)) return
        // A network printer needs neither Bluetooth permission nor Bluetooth on.
        if (!printer.canPrintNow) return
        try {
            // Allowed from the background for a companion app; without it the print is tried anyway.
            setForeground(PrintNotification.foregroundInfo(applicationContext))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.PRINTER, "Worker could not go to the foreground: ${e.message}")
        }
        try {
            val done = printer.printWaiting(close = true, pollFirst = false)
            logInfo(Tag.PRINTER, "Worker print ${if (done) "done" else "left faxes waiting"}")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.PRINTER, "Worker print failed: ${e.message}")
        }
    }

    companion object {
        private const val NAME = "facsimile-poll"
        private const val PUSH_NAME = "facsimile-push"
        private const val PUSH = "push"

        fun schedule(context: Context) {
            val request = PeriodicWorkRequestBuilder<PollWorker>(15, TimeUnit.MINUTES)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(NAME, ExistingPeriodicWorkPolicy.KEEP, request)
        }

        /** One run now, expedited, for a push: fetches, prints what it can and posts the notification. */
        fun runNow(context: Context) {
            val request = OneTimeWorkRequestBuilder<PollWorker>()
                .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setInputData(workDataOf(PUSH to true))
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(PUSH_NAME, ExistingWorkPolicy.APPEND_OR_REPLACE, request)
        }
    }
}
