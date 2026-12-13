package com.artifact.facsimile

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.CancellationException
import java.util.concurrent.TimeUnit

/**
 * Covers the app being closed: every 15 minutes (WorkManager's shortest
 * period), one short poll, rendering anything that came. There is no push:
 * there is no Firebase project. What came is printed too when a printer is
 * saved, from a foreground job of type connectedDevice; a fax that does not
 * print stays unprinted and prints when the printer next appears.
 */
class PollWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val machine = Machine.get(applicationContext)
        if (machine.needsSetup) return Result.success()
        if (machine.isPolling) {
            logInfo(Tag.MACHINE, "Worker: the app is polling; nothing to do")
            return Result.success()
        }
        return try {
            var count = 0
            // Drain what is waiting, a few at most.
            while (count < 5 && machine.pollOnce(wait = 5, printNow = false)) count++
            logInfo(Tag.MACHINE, "Worker polled; $count transmissions")
            printReceived(count)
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
            val done = printer.printWaiting(close = true)
            logInfo(Tag.PRINTER, "Worker print ${if (done) "done" else "left faxes waiting"}")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.PRINTER, "Worker print failed: ${e.message}")
        }
    }

    companion object {
        private const val NAME = "facsimile-poll"

        fun schedule(context: Context) {
            val request = PeriodicWorkRequestBuilder<PollWorker>(15, TimeUnit.MINUTES)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(NAME, ExistingPeriodicWorkPolicy.KEEP, request)
        }
    }
}
