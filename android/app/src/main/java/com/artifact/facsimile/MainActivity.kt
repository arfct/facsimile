package com.artifact.facsimile

import android.content.Intent
import android.os.Bundle
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/** The roll, and the sheets over it: STATION, PRINTER, FAX and (debug) WIDGETS. */
class MainActivity : ComponentActivity() {
    enum class Sheet { NONE, SETUP, COMPOSE, WIDGETS, PRINTER }

    private var sheet by mutableStateOf(Sheet.NONE)
    private lateinit var station: Station

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        station = Station.get(this)
        FaxRenderer.attachHost(findViewById<ViewGroup>(android.R.id.content))
        if (savedInstanceState == null) handleDebug(intent)
        val registering = BuildConfig.DEBUG && intent?.getStringExtra("number") != null
        if (station.needsSetup && sheet == Sheet.NONE && !DebugHooks.skipSetup && !registering) sheet = Sheet.SETUP
        if (!station.needsSetup) PollWorker.schedule(this)
        setContent {
            FacsimileTheme {
                RollScreen(station, onSetup = { sheet = Sheet.SETUP }, onCompose = { sheet = Sheet.COMPOSE })
                when (sheet) {
                    Sheet.NONE -> Unit
                    Sheet.SETUP -> SetupSheet(station, onPrinter = { sheet = Sheet.PRINTER }) { sheet = Sheet.NONE }
                    Sheet.COMPOSE -> ComposeSheet(station, SharedContent(), null) { sheet = Sheet.NONE }
                    Sheet.WIDGETS -> WidgetPreviews(station) { sheet = Sheet.NONE }
                    Sheet.PRINTER -> PrinterSheet { sheet = if (station.needsSetup) Sheet.SETUP else Sheet.NONE }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleDebug(intent)
    }

    private fun handleDebug(intent: Intent?) {
        if (!BuildConfig.DEBUG || intent == null) return
        DebugHooks.run(this, station, intent) { show ->
            sheet = when (show) {
                "setup" -> Sheet.SETUP
                "compose" -> Sheet.COMPOSE
                "widgets" -> Sheet.WIDGETS
                "printer" -> Sheet.PRINTER
                else -> sheet
            }
        }
    }

    override fun onResume() {
        super.onResume()
        station.reload()
        station.startPolling()
        // A fax that did not print is printed now if the printer is there.
        Printer.get(this).connectIfWaiting()
    }

    override fun onPause() {
        super.onPause()
        station.stopPolling()
    }

    override fun onDestroy() {
        FaxRenderer.attachHost(null)
        super.onDestroy()
    }
}
