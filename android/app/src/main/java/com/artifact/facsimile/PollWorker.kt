package com.artifact.facsimile

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import java.util.concurrent.TimeUnit

/**
 * Covers the app being closed: every 15 minutes (WorkManager's shortest
 * period), one short poll, rendering anything that came. There is no push:
 * there is no Firebase project.
 */
class PollWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val station = Station.get(applicationContext)
        if (station.needsSetup) return Result.success()
        if (station.isPolling) {
            logInfo(Tag.STATION, "Worker: the app is polling; nothing to do")
            return Result.success()
        }
        return try {
            var count = 0
            // Drain what is waiting, a few at most.
            while (count < 5 && station.pollOnce(wait = 5)) count++
            logInfo(Tag.STATION, "Worker polled; $count transmissions")
            Result.success()
        } catch (e: Exception) {
            logError(Tag.STATION, "Worker poll failed: ${e.message}")
            Result.retry()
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
