package com.artifact.facsimile

import android.content.Intent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.clearAndSetSemantics
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import androidx.lifecycle.lifecycleScope
import android.os.Bundle
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue

/**
 * The roll, and the sheets over it: FAX NUMBER, a machine's page, ADD MACHINE, FAX, ADD and (debug) WIDGETS.
 * Opens links to a person (`https://facsimile.fyi/to/…`, `facsimile://to/…`):
 * the add sheet, or after setup when there is no machine yet. Opens a
 * reader's pairing link (`https://facsimile.fyi/r/…`, `facsimile://r/…`):
 * PAIR THIS E-READER?
 */
class MainActivity : ComponentActivity() {
    enum class Sheet { NONE, SETUP, COMPOSE, ADD, WIDGETS, WIDGETS_SHORT, MACHINE, ADD_MACHINE, READER, PAIR_READER, NUMBER, ADD_NUMBER, SERVER_PRINTER }

    private var sheet by mutableStateOf(Sheet.NONE)
    /** The machine whose page is open: a printer's address, or null for ON SCREEN. */
    private var machineShown by mutableStateOf<String?>(null)
    /** The printer by server shown; null is ADD BY SERVER. */
    private var serverPrinterShown by mutableStateOf<String?>(null)
    /** ADD MACHINE opened the page shown, with this many printers by server then. Null from the list. */
    private var addingFrom: Int? = null
    /** The address whose page is open (linked numbers). */
    private var numberShown by mutableStateOf<String?>(null)
    private var adding by mutableStateOf<DeepLink?>(null)
    /** The code of the reader a pairing link asks to pair, normalized. */
    private var pairing by mutableStateOf<String?>(null)
    private lateinit var machine: Machine

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        machine = Machine.get(this)
        FaxRenderer.attachHost(findViewById<ViewGroup>(android.R.id.content))
        if (savedInstanceState == null) {
            handleDebug(intent)
            handleLink(intent)
        }
        val registering = BuildConfig.DEBUG && intent?.getStringExtra("number") != null
        // Turned with the FAX view open: it opens again as it was.
        if (sheet == Sheet.NONE && machine.composing.value != null) sheet = Sheet.COMPOSE
        if (machine.needsSetup && sheet == Sheet.NONE && !DebugHooks.skipSetup && !registering) sheet = Sheet.SETUP
        if (!machine.needsSetup) {
            PollWorker.schedule(this)
            Push.register(this)
            if (savedInstanceState == null) machine.publishShortcuts()
        }
        setContent {
            FacsimileTheme {
                val config by machine.config.collectAsState()
                val people by machine.people.collectAsState()
                val notifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
                    logInfo(Tag.PUSH, "Notifications ${if (granted) "allowed" else "not allowed"}")
                    FaxNotifications.refreshSwitch(this@MainActivity)
                }
                // A link kept from before setup opens once the machine is claimed and setup is closed.
                // Then, once, Android 13 and later ask to allow notifications (push decision 10): only when the
                // number was claimed here, not at the launch of a machine already claimed (fax-states plan).
                var claiming by rememberSaveable { mutableStateOf(false) }
                LaunchedEffect(config?.isRegistered, sheet) {
                    if (config?.isRegistered != true) claiming = true
                    if (machine.signedOut.value && sheet == Sheet.NONE) sheet = Sheet.SETUP
                    if (config?.isRegistered == true && sheet == Sheet.NONE) {
                        machine.pendingLink?.let {
                            machine.pendingLink = null
                            open(it)
                        }
                        if (claiming) {
                            claiming = false
                            FaxNotifications.askOnce(this@MainActivity) { notifications.launch(it) }
                        }
                    }
                }
                val onRoll = sheet == Sheet.NONE
                // Under a sheet the roll is covered, so TalkBack passes over it.
                Box(if (onRoll) Modifier else Modifier.clearAndSetSemantics {}) {
                    RollScreen(
                        machine,
                        onSetup = { sheet = Sheet.SETUP },
                        onCompose = { compose(null) },
                        onReply = { from ->
                            val handle = from.handle ?: return@RollScreen
                            compose(machine.people.value.firstOrNull { it.handle == handle }?.recipient ?: Recipient(from.name, "~$handle"))
                        },
                        onAddSender = { from -> from.handle?.let { open(DeepLink(it, from.name)) } },
                        onSendAgain = { sendAgain(it) },
                        onForward = { forward(it) },
                    )
                }
                // A fax not sent opens again once nothing else is open; so does one a link was opened over.
                val unsent by machine.unsent.collectAsState()
                val composing by machine.composing.collectAsState()
                LaunchedEffect(unsent, composing, sheet) {
                    if (sheet == Sheet.NONE && (machine.composing.value != null || machine.reopenUnsent())) sheet = Sheet.COMPOSE
                }
                // The roll's ground is dark in the dark theme, and its housing at the bottom always is; sheets are light.
                SystemBars(lightTop = !onRoll || !isSystemInDarkTheme(), lightBottom = !onRoll)
                // Takes the taps a sheet leaves, which would reach the roll's buttons under it.
                if (!onRoll) Box(Modifier.fillMaxSize().pointerInput(Unit) {})
                when (sheet) {
                    Sheet.NONE -> Unit
                    Sheet.SETUP -> SetupSheet(
                        machine,
                        onMachine = { machineShown = it; sheet = Sheet.MACHINE },
                        onAddMachine = { sheet = Sheet.ADD_MACHINE },
                        onReader = { addingFrom = null; sheet = Sheet.READER },
                        onNumber = { numberShown = it; sheet = Sheet.NUMBER },
                        onAddNumber = { sheet = Sheet.ADD_NUMBER },
                        onServerPrinter = { addingFrom = null; serverPrinterShown = it; sheet = Sheet.SERVER_PRINTER },
                        onNotifications = { on -> FaxNotifications.setOn(this@MainActivity, on) { notifications.launch(it) } },
                    ) { sheet = Sheet.NONE }
                    Sheet.NUMBER -> numberShown?.let { NumberSheet(machine, it) { sheet = Sheet.SETUP } }
                    Sheet.ADD_NUMBER -> AddNumberSheet(machine) { sheet = Sheet.SETUP }
                    Sheet.COMPOSE -> composing?.let { composer ->
                        key(composer) {
                            ComposeSheet(
                                machine,
                                composer,
                                onSend = {
                                    sheet = Sheet.NONE
                                    machine.send(composer)
                                },
                            ) {
                                machine.doneComposing()
                                sheet = Sheet.NONE
                            }
                        }
                    }
                    Sheet.ADD -> adding?.let { link ->
                        AddPersonSheet(
                            link = link,
                            saved = people.firstOrNull { it.handle == link.handle },
                            onAdd = { person ->
                                machine.save(person)
                                adding = null
                                sheet = Sheet.NONE
                            },
                            onFax = { person ->
                                machine.save(person)
                                adding = null
                                compose(person.recipient)
                            },
                            onCancel = { adding = null; sheet = Sheet.NONE },
                        )
                    }
                    Sheet.WIDGETS -> WidgetPreviews(machine) { sheet = Sheet.NONE }
                    Sheet.WIDGETS_SHORT -> WidgetPreviews(machine, short = true) { sheet = Sheet.NONE }
                    Sheet.MACHINE -> MachineSheet(machineShown) { sheet = Sheet.SETUP }
                    Sheet.ADD_MACHINE -> AddMachineSheet(
                        onReader = { addingFrom = serverPrinterCount(); sheet = Sheet.READER },
                        onServer = { addingFrom = serverPrinterCount(); serverPrinterShown = null; sheet = Sheet.SERVER_PRINTER },
                    ) { sheet = Sheet.SETUP }
                    Sheet.SERVER_PRINTER -> ServerPrinterSheet(machine, serverPrinterShown) {
                        // Added, or from the list: the list. Cancelled: back to ADD MACHINE.
                        sheet = if (addingFrom == serverPrinterCount()) Sheet.ADD_MACHINE else Sheet.SETUP
                    }
                    Sheet.READER -> ReaderSheet {
                        sheet = if (addingFrom != null && !Reader.get(this@MainActivity).isSetUp.value) Sheet.ADD_MACHINE else Sheet.SETUP
                    }
                    Sheet.PAIR_READER -> pairing?.let { code ->
                        ReaderPairSheet(code) {
                            pairing = null
                            sheet = if (machine.needsSetup) Sheet.SETUP else Sheet.NONE
                        }
                    }
                }
            }
        }
    }

    private fun serverPrinterCount() = ServerPrinters.get(this).list.value.size

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleDebug(intent)
        handleLink(intent)
    }

    /**
     * A reader's pairing link, or a link to a person. Anything else (another
     * kind, a bad handle or code) just opens the app. A pairing link on an
     * unclaimed machine opens its sheet too, which says to finish setup first.
     */
    private fun handleLink(intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW) return
        ReaderCode.parseLink(intent.dataString)?.let { code ->
            logInfo(Tag.MACHINE, "Link to pair a reader")
            pairing = code
            sheet = Sheet.PAIR_READER
            return
        }
        val link = DeepLink.parse(intent.dataString)
        logInfo(Tag.MACHINE, if (link == null) "Ignored a link that is not to a person" else "Link to ${link.handle}")
        if (link == null) return
        if (machine.needsSetup) {
            // Kept until the machine is claimed; setup opens as it would anyway.
            machine.pendingLink = link
            return
        }
        open(link)
    }

    private fun compose(to: Recipient?, attached: AttachedFax? = null) {
        machine.compose(Composer(this, machine, SharedContent(images = DebugHooks.composePhotos), initial = to, attached = attached))
        sheet = Sheet.COMPOSE
    }

    /** Opens the FAX sheet with a sent fax attached, once its HTML and photos are read. */
    private fun sendAgain(fax: SentFax) {
        lifecycleScope.launch {
            val attached = withContext(Dispatchers.IO) { AttachedFax.again(fax, machine.sentStore) }
            if (attached == null) logError(Tag.SHARE, "Nothing kept of ${fax.id} to send again") else compose(null, attached)
        }
    }

    /** Opens the FAX sheet with a received fax attached, to nobody yet, once its source is read. */
    private fun forward(fax: SavedFax) {
        lifecycleScope.launch {
            val attached = withContext(Dispatchers.IO) { AttachedFax.forward(fax, machine.store) }
            if (attached == null) logError(Tag.SHARE, "Nothing kept of ${fax.id} to forward") else compose(null, attached)
        }
    }

    private fun open(link: DeepLink) {
        adding = link
        sheet = Sheet.ADD
    }

    private fun handleDebug(intent: Intent?) {
        if (!BuildConfig.DEBUG || intent == null) return
        DebugHooks.run(this, machine, intent) { show ->
            sheet = when (show) {
                "setup" -> Sheet.SETUP
                "compose" -> { compose(null); Sheet.COMPOSE }
                "send_again" -> {
                    DebugHooks.sendAgain?.let { machine.sent.value.getOrNull(it) }?.let { sendAgain(it) }
                    sheet
                }
                "forward" -> {
                    DebugHooks.forward?.let { machine.faxes.value.getOrNull(it) }?.let { forward(it) }
                    sheet
                }
                "widgets" -> Sheet.WIDGETS
                "widgets_short" -> Sheet.WIDGETS_SHORT
                "machine", "printer" -> {
                    // The first printer's page, or ON SCREEN's with none.
                    machineShown = Printer.get(this).printers.value.firstOrNull()?.address
                    Sheet.MACHINE
                }
                "add_machine" -> Sheet.ADD_MACHINE
                "add_by_server" -> { serverPrinterShown = null; Sheet.SERVER_PRINTER }
                "server_printer" -> {
                    serverPrinterShown = ServerPrinters.get(this).list.value.firstOrNull()?.id
                    Sheet.SERVER_PRINTER
                }
                "reader" -> Sheet.READER
                "number" -> {
                    // The first address that is not the default, or the only one.
                    val shown = machine.config.value?.let { Numbers.shown(it) }.orEmpty()
                    numberShown = (shown.firstOrNull { !it.isDefault } ?: shown.firstOrNull())?.number
                    if (numberShown == null) sheet else Sheet.NUMBER
                }
                "add_number" -> Sheet.ADD_NUMBER
                else -> sheet
            }
        }
    }

    override fun onResume() {
        super.onResume()
        FaxNotifications.refreshSwitch(this)
        machine.reload()
        machine.startPolling()
        machine.setActive(true)
        // At launch and on each return: a new renderer package, if a deploy made one.
        val server = machine.config.value?.server
        lifecycleScope.launch { RendererPackage.check(this@MainActivity, server, "foreground") }
        // A fax that did not print is printed now if the printer is there.
        val printer = Printer.get(this)
        printer.connectIfWaiting()
        // Background printing: read the association again, and keep the printer's presence observed.
        PrinterCompanion.get(this).refresh(printer.printers.value)
    }

    override fun onPause() {
        super.onPause()
        machine.setActive(false)
        machine.stopPolling()
    }

    override fun onDestroy() {
        FaxRenderer.attachHost(null)
        if (isFinishing) machine.doneComposing()
        super.onDestroy()
    }
}
