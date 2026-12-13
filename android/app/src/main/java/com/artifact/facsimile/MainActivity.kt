package com.artifact.facsimile

import android.content.Intent
import android.os.Bundle
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/**
 * The roll, and the sheets over it: STATION, PRINTER, FAX, ADD and (debug) WIDGETS.
 * Opens links to a person (`https://facsimile.fyi/to/…`, `facsimile://to/…`):
 * the add sheet, or after setup when there is no station yet.
 */
class MainActivity : ComponentActivity() {
    enum class Sheet { NONE, SETUP, COMPOSE, ADD, WIDGETS, WIDGETS_SHORT, PRINTER }

    private var sheet by mutableStateOf(Sheet.NONE)
    private var adding by mutableStateOf<DeepLink?>(null)
    private var composeTo by mutableStateOf<Recipient?>(null)
    private lateinit var station: Station

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        station = Station.get(this)
        FaxRenderer.attachHost(findViewById<ViewGroup>(android.R.id.content))
        if (savedInstanceState == null) {
            handleDebug(intent)
            handleLink(intent)
        }
        val registering = BuildConfig.DEBUG && intent?.getStringExtra("number") != null
        if (station.needsSetup && sheet == Sheet.NONE && !DebugHooks.skipSetup && !registering) sheet = Sheet.SETUP
        if (!station.needsSetup) PollWorker.schedule(this)
        setContent {
            FacsimileTheme {
                val config by station.config.collectAsState()
                val people by station.people.collectAsState()
                // A link kept from before setup opens once the station is claimed and setup is closed.
                LaunchedEffect(config?.isRegistered, sheet) {
                    if (config?.isRegistered == true && sheet == Sheet.NONE) {
                        station.pendingLink?.let {
                            station.pendingLink = null
                            open(it)
                        }
                    }
                }
                RollScreen(
                    station,
                    onSetup = { sheet = Sheet.SETUP },
                    onCompose = { composeTo = null; sheet = Sheet.COMPOSE },
                    onReply = { from ->
                        val handle = from.handle ?: return@RollScreen
                        composeTo = station.people.value.firstOrNull { it.handle == handle }?.recipient
                            ?: Recipient(from.name, "~$handle")
                        sheet = Sheet.COMPOSE
                    },
                    onAddSender = { from -> from.handle?.let { open(DeepLink(it, from.name)) } },
                )
                when (sheet) {
                    Sheet.NONE -> Unit
                    Sheet.SETUP -> SetupSheet(station, onPrinter = { sheet = Sheet.PRINTER }) { sheet = Sheet.NONE }
                    Sheet.COMPOSE -> ComposeSheet(station, SharedContent(), null, composeTo) { composeTo = null; sheet = Sheet.NONE }
                    Sheet.ADD -> adding?.let { link ->
                        AddPersonSheet(
                            link = link,
                            saved = people.firstOrNull { it.handle == link.handle },
                            onAdd = { person ->
                                station.save(person)
                                adding = null
                                sheet = Sheet.NONE
                            },
                            onFax = { person ->
                                station.save(person)
                                adding = null
                                composeTo = person.recipient
                                sheet = Sheet.COMPOSE
                            },
                            onCancel = { adding = null; sheet = Sheet.NONE },
                        )
                    }
                    Sheet.WIDGETS -> WidgetPreviews(station) { sheet = Sheet.NONE }
                    Sheet.WIDGETS_SHORT -> WidgetPreviews(station, short = true) { sheet = Sheet.NONE }
                    Sheet.PRINTER -> PrinterSheet { sheet = if (station.needsSetup) Sheet.SETUP else Sheet.NONE }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleDebug(intent)
        handleLink(intent)
    }

    /** A link to a person. Anything else (another kind, a bad handle) just opens the app. */
    private fun handleLink(intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW) return
        val link = DeepLink.parse(intent.dataString)
        logInfo(Tag.STATION, if (link == null) "Ignored a link that is not to a person" else "Link to ${link.handle}")
        if (link == null) return
        if (station.needsSetup) {
            // Kept until the station is claimed; setup opens as it would anyway.
            station.pendingLink = link
            return
        }
        open(link)
    }

    private fun open(link: DeepLink) {
        adding = link
        sheet = Sheet.ADD
    }

    private fun handleDebug(intent: Intent?) {
        if (!BuildConfig.DEBUG || intent == null) return
        DebugHooks.run(this, station, intent) { show ->
            sheet = when (show) {
                "setup" -> Sheet.SETUP
                "compose" -> Sheet.COMPOSE
                "widgets" -> Sheet.WIDGETS
                "widgets_short" -> Sheet.WIDGETS_SHORT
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
        val printer = Printer.get(this)
        printer.connectIfWaiting()
        // Background printing: read the association again, and keep the printer's presence observed.
        PrinterCompanion.get(this).refresh(printer.saved.value)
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
