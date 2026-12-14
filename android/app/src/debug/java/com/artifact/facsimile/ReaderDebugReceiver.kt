package com.artifact.facsimile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/** Debug builds only: runs [Reader.discover] from adb and logs the result. Installs nothing. */
class ReaderDebugReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val done = goAsync()
        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            try {
                val found = Reader.get(context).discover()
                logInfo(Tag.READER, "Debug find: ${if (found.isEmpty()) "none" else found.joinToString { "${it.host} (${it.name})" }}")
            } catch (e: Exception) {
                logError(Tag.READER, "Debug find failed: ${e.message}")
            } finally {
                done.finish()
            }
        }
    }
}
