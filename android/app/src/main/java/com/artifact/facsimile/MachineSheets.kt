package com.artifact.facsimile

import android.bluetooth.BluetoothAdapter
import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.OutlinedTextField
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

/**
 * The machines a fax comes out on, in FAX NUMBER: ON SCREEN (this phone's roll) first, then each
 * printer added, the default marked, then the printers by server and the paired e-reader. Tapping
 * one opens its page; ADD MACHINE adds one ([AddMachineSheet]). docs/plans/2026-12-13-fast-multi-printer.md, "Machines".
 */
@Composable
fun MachinesSection(enabled: Boolean, onOpen: (String?) -> Unit, onAdd: () -> Unit, onServer: (String) -> Unit = {}, onReader: () -> Unit = {}) {
    val context = LocalContext.current
    val printer = remember { Printer.get(context) }
    val serverPrinters = remember { ServerPrinters.get(context) }
    val byServer by serverPrinters.list.collectAsState()
    val seen by serverPrinters.seen.collectAsState()
    val printers by printer.printers.collectAsState()
    val statuses by printer.statuses.collectAsState()
    val default by printer.defaultMachine.collectAsState()
    val reader by remember { Reader.get(context) }.isSetUp.collectAsState()

    SectionLabel("FAX MACHINES")
    val self = thisDevice(context)
    MachineRow(self, "VIRTUAL POCKET FAX", default == null, enabled, Modifier.testTag("machine-onscreen")) { onOpen(null) }
    printers.forEachIndexed { i, p ->
        val status = statuses[p.address.uppercase()] ?: PrinterStatus()
        val isDefault = PrinterBook.isDefault(p, default)
        MachineRow(
            p.displayName.uppercase(),
            Machines.brief(p, status, isDefault, printer.waitingFor(p.address)),
            isDefault,
            enabled,
            Modifier.testTag("machine-$i"),
        ) { onOpen(p.address) }
    }
    // Printers by server: the server prints on them, not this phone (ServerPrinters.kt).
    byServer.forEachIndexed { i, p ->
        MachineRow(p.name.uppercase(), "BY SERVER", false, enabled, Modifier.testTag("server-printer-$i"), status = ServerPrinterSetup.status(seen[p.id])) { onServer(p.id) }
    }
    if (reader) MachineRow("CROSSPOINT E-READER", "PAIRED", false, enabled, Modifier.testTag("machine-reader")) { onReader() }
    Row(
        Modifier.fillMaxWidth().clickable(enabled = enabled, onClick = onAdd).padding(horizontal = 16.dp, vertical = 14.dp).testTag("machine-add"),
    ) { Text("ADD MACHINE", color = MaterialTheme.colorScheme.primary) }
    HorizontalDivider(Modifier.padding(horizontal = 16.dp))
}

@Composable
private fun MachineRow(name: String, brief: String, isDefault: Boolean, enabled: Boolean, modifier: Modifier, status: String? = null, onClick: () -> Unit) {
    Row(
        modifier.fillMaxWidth().clickable(enabled = enabled, onClick = onClick).padding(horizontal = 16.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(name)
            Text(brief, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.secondary)
            status?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.secondary) }
        }
        if (isDefault) Text("DEFAULT", color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelMedium)
        Text("  ›", color = MaterialTheme.colorScheme.secondary)
    }
    HorizontalDivider(Modifier.padding(horizontal = 16.dp))
}

/** Pure text for the machine rows, tested. */
object Machines {
    /** A printer's row under its name: its model, then OFF or how it is. */
    fun brief(p: SavedPrinter, status: PrinterStatus, isDefault: Boolean, waiting: Int): String {
        val state = when {
            !p.enabled && !isDefault -> "OFF"
            status.phase == PrinterStatus.Phase.FAILED -> status.label
            waiting > 0 -> "${status.label}, $waiting WAITING"
            else -> status.label
        }
        return "${p.profile.label}, $state"
    }
}

/**
 * Turns on background printing for a printer (a companion association, see [PrinterCompanion]),
 * then connects to it if asked. [after] runs once the system's dialog is answered.
 */
@Composable
private fun rememberBackgroundPrinting(after: () -> Unit = {}): (SavedPrinter, Boolean) -> Unit {
    val context = LocalContext.current
    val printer = remember { Printer.get(context) }
    val companion = remember { PrinterCompanion.get(context) }
    val then by rememberUpdatedState(after)
    // Connect once the companion dialog is answered: a printer that is connected stops advertising, and the dialog looks for it.
    var connectAfter by remember { mutableStateOf<String?>(null) }

    fun answered() {
        connectAfter?.let(printer::connectLater)
        connectAfter = null
        then()
    }

    val dialog = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { r ->
        companion.onDialogResult(r.resultCode, printer.printers.value)
        answered()
    }
    return { p, thenConnect ->
        connectAfter = if (thenConnect) p.address else null
        // A printer held connected does not advertise, and the system's dialog would not find it.
        if (!thenConnect) printer.release(p.address)
        companion.associate(p, launch = { dialog.launch(IntentSenderRequest.Builder(it).build()) }, done = { answered() })
    }
}

/**
 * One machine's page. ON SCREEN ([address] null): what it is and MAKE DEFAULT. A printer: DEFAULT,
 * PRINTS FAXES, model, connection, kind, status, background printing, ROTATE, STORE THEN
 * PRINT where the model takes it, MAKE DEFAULT, CONNECT, PRINT TEST SHEET and REMOVE.
 */
@Composable
fun MachineSheet(address: String?, onDone: () -> Unit) {
    val context = LocalContext.current
    val printer = remember { Printer.get(context) }
    val printers by printer.printers.collectAsState()
    val statuses by printer.statuses.collectAsState()
    val default by printer.defaultMachine.collectAsState()
    val companion = remember { PrinterCompanion.get(context) }
    val associated by companion.associated.collectAsState()
    val scope = rememberCoroutineScope()
    val turnOnBackground = rememberBackgroundPrinting()
    val access = rememberLocalNetworkAccess()
    BackHandler(onBack = onDone)

    val p = address?.let { a -> printers.firstOrNull { BackgroundPrinting.sameAddress(it.address, a) } }
    LaunchedEffect(printers.map { it.address }) { companion.refresh(printers) }
    // Removed: back to the list.
    if (address != null && p == null) {
        LaunchedEffect(Unit) { onDone() }
        return
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding()) {
        SheetBar(title = p?.displayName?.uppercase() ?: thisDevice(context), leading = "DONE" to onDone, trailing = null)
        Column(Modifier.verticalScroll(rememberScrollState())) {
            if (p == null) {
                Note("THE ROLL ON ${thisDevice(context)}'S SCREEN. IT SHOWS EVERY FAX.")
                Field("DEFAULT", if (default == null) "YES" else "NO", Modifier.testTag("machine-default"))
                if (default != null) {
                    TextButton(
                        onClick = { printer.setDefault(null) },
                        modifier = Modifier.padding(horizontal = 8.dp).testTag("machine-make-default"),
                    ) { Text("MAKE DEFAULT") }
                }
                Note("AS THE DEFAULT, FAXES ARE SHOWN, NOT PRINTED. THE NEAREST PRINTER WITH PRINTS FAXES ON STILL PRINTS THEM.")
                return@Column
            }
            val isDefault = PrinterBook.isDefault(p, default)
            val status = statuses[p.address.uppercase()] ?: PrinterStatus()
            val busy = status.phase == PrinterStatus.Phase.CONNECTING || status.phase == PrinterStatus.Phase.PRINTING
            val waiting = printer.waitingFor(p.address)
            val background = p.address.uppercase() in associated
            Field("DEFAULT", if (isDefault) "YES" else "NO", Modifier.testTag("machine-default"))
            if (isDefault) {
                Field("PRINTS FAXES", "YES")
            } else {
                Toggle("PRINTS FAXES", p.enabled, Modifier.testTag("machine-on")) { printer.setEnabled(p.address, it) }
            }
            val network = p.transport == PrinterTransport.NETWORK
            Field("MODEL", p.profile.label)
            Field("CONNECTION", p.transport.label, Modifier.testTag("machine-connection"))
            if (network) {
                AddressField(p.address) { text -> printer.setAddress(p.address, text) != null }
            } else {
                Field("KIND", p.dialect?.label ?: "NOT KNOWN YET")
            }
            Field(
                "STATUS",
                if (!p.enabled) "OFF" else if (waiting > 0 && status.phase != PrinterStatus.Phase.FAILED) "${status.label}, $waiting WAITING" else status.label,
                Modifier.testTag("machine-status"),
            )
            if (!network) Field("IN THE BACKGROUND", BackgroundPrinting.label(companion.isSupported, background), Modifier.testTag("machine-background"))
            Toggle("ROTATE", p.rotate, Modifier.testTag("machine-rotate")) { printer.setRotate(p.address, it) }
            Note("ROTATE PRINTS THE FAX UPSIDE DOWN, SO ITS BOTTOM COMES OUT FIRST.")
            if (p.profile.isReceipt || p.profile.storesBands) {
                SectionLabel("MORE SETTINGS", Modifier.testTag("machine-more"))
                if (p.profile.isReceipt) {
                    Toggle("CUT", p.cut, Modifier.testTag("machine-cut")) { printer.setCut(p.address, it) }
                    if (p.profile.beeps) Toggle("BEEP", p.beep, Modifier.testTag("machine-beep")) { printer.setBeep(p.address, it) }
                }
                if (p.profile.storesBands) {
                    Toggle("STORE THEN PRINT", p.storeBands, Modifier.testTag("machine-bands")) { printer.setStoreBands(p.address, it) }
                }
                Note(moreSettingsNote(p.profile))
            }
            if (!isDefault) {
                TextButton(
                    onClick = { printer.setDefault(p.address) },
                    modifier = Modifier.padding(horizontal = 8.dp).testTag("machine-make-default"),
                ) { Text("MAKE DEFAULT") }
            }
            Row(Modifier.padding(horizontal = 8.dp)) {
                // A network printer needs local network access first (Android 17, LocalNetwork.kt).
                fun go(block: suspend () -> Unit) = if (network) access.run { scope.launch { block() } } else { scope.launch { block() }; Unit }
                TextButton(onClick = { go { printer.connect(p.address) } }, enabled = !busy && (p.enabled || network)) { Text(if (network) "CHECK" else "CONNECT") }
                TextButton(onClick = { go { printer.printTestSheet(p.address) } }, enabled = !busy) { Text("PRINT TEST SHEET") }
                TextButton(onClick = { printer.remove(p.address) }, enabled = !busy, modifier = Modifier.testTag("machine-remove")) { Text("REMOVE") }
            }
            if (network && (access.denied || !access.isGranted)) {
                Note(LocalNetwork.DENIED)
                TextButton(onClick = { if (access.denied) access.openSettings() else access.run {} }, modifier = Modifier.padding(horizontal = 8.dp)) { Text(if (access.denied) "SETTINGS" else "ALLOW") }
            }
            if (network) Note("A NETWORK PRINTER PRINTS WHEN THE APP IS OPEN OR CHECKS FOR FAXES IN THE BACKGROUND.")
            if (companion.isSupported && !background && p.enabled && !network) {
                TextButton(
                    onClick = { turnOnBackground(p, false) },
                    enabled = !busy,
                    modifier = Modifier.padding(horizontal = 8.dp).testTag("machine-background-on"),
                ) { Text("TURN ON BACKGROUND PRINTING") }
                Note("WITH IT ON, A FAX THAT CAME WHILE THE APP WAS CLOSED PRINTS WHEN THE PRINTER IS SWITCHED ON NEARBY. THE PHONE ASKS TO FIND THE PRINTER: SWITCH IT ON FIRST.")
            }
        }
    }
}

/**
 * ADD MACHINE: ADD CROSSPOINT E-READER and ADD BY SERVER, then a scan for printers. Low Energy printers are found by scanning; a Classic printer
 * is paired in the phone's Bluetooth settings first and then listed here. Adding a printer also
 * asks the system to make it a companion device, which turns background printing on for it (see
 * [PrinterCompanion]); the page closes once that is answered.
 */
@Composable
fun AddMachineSheet(onReader: () -> Unit, onServer: () -> Unit, onDone: () -> Unit) {
    val context = LocalContext.current
    val printer = remember { Printer.get(context) }
    val printers by printer.printers.collectAsState()
    val found by printer.found.collectAsState()
    val scanning by printer.scanning.collectAsState()
    // Bumped when a permission or Bluetooth answer comes back, to read them again.
    var asked by remember { mutableIntStateOf(0) }
    val allowed = remember(asked) { printer.hasPermission() }
    val on = remember(asked) { printer.isBluetoothOn }
    var scanned by remember { mutableStateOf(false) }
    var showOthers by remember { mutableStateOf(false) }
    val companion = remember { PrinterCompanion.get(context) }
    val reader by remember { Reader.get(context) }.isSetUp.collectAsState()
    val turnOnBackground = rememberBackgroundPrinting(after = onDone)

    fun add(d: FoundDevice) {
        if (!companion.isSupported) {
            printer.add(d)
            onDone()
            return
        }
        turnOnBackground(printer.add(d, connect = false), true)
    }

    val turnOn = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        asked++
        if (printer.isBluetoothOn) {
            scanned = true
            printer.startScan()
        }
    }
    val permissions = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        asked++
        if (printer.hasPermission()) {
            if (printer.isBluetoothOn) {
                scanned = true
                printer.startScan()
            } else turnOn.launch(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE))
        }
    }

    fun scan() {
        when {
            !printer.hasPermission() -> permissions.launch(Printer.PERMISSIONS)
            !printer.isBluetoothOn -> turnOn.launch(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE))
            else -> {
                scanned = true
                printer.startScan()
            }
        }
    }

    DisposableEffect(Unit) { onDispose { printer.stopScan() } }
    BackHandler(onBack = onDone)

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding()) {
        SheetBar(title = "ADD MACHINE", leading = "CANCEL" to onDone, trailing = null)
        Column(Modifier.verticalScroll(rememberScrollState())) {
            // One reader per machine: a paired one is in the list, and its page pairs another.
            if (!reader) AddRow("ADD CROSSPOINT E-READER", "machine-add-reader", onReader)
            AddRow("ADD BY SERVER", "machine-add-by-server", onServer)
            Note("A RECEIPT PRINTER PRINTS EACH FAX AS IT COMES IN. TURN IT ON, NEAR THIS PHONE OR ON ITS NETWORK.")
            SectionLabel("NEARBY")
            when {
                !printer.hasBluetooth -> Note("THIS PHONE HAS NO BLUETOOTH.")
                else -> {
                    TextButton(
                        onClick = { if (scanning) printer.stopScan() else scan() },
                        modifier = Modifier.padding(horizontal = 8.dp).testTag("printer-scan"),
                    ) { Text(if (scanning) "SCANNING, TAP TO STOP" else "SCAN") }
                    if (!allowed) Note("FINDING A PRINTER NEEDS PERMISSION FOR NEARBY DEVICES.")
                    else if (!on) Note("BLUETOOTH IS OFF.")
                    val fresh = found.filter { d -> printers.none { BackgroundPrinting.sameAddress(it.address, d.address) } }
                    val (likely, others) = fresh.partition { it.likely }
                    for (d in likely) FoundRow(d) { add(d) }
                    if (allowed && on && !scanning && likely.isEmpty() && scanned) Note("NO PRINTER FOUND. IS IT ON?")
                    if (others.isNotEmpty()) {
                        TextButton(
                            onClick = { showOthers = !showOthers },
                            modifier = Modifier.padding(horizontal = 8.dp).testTag("printer-others"),
                        ) { Text(if (showOthers) "HIDE OTHER DEVICES" else "SHOW ${others.size} OTHER DEVICES") }
                        if (showOthers) for (d in others) FoundRow(d) { add(d) }
                    }
                    Note("PRINTERS OF A KNOWN MODEL ARE LISTED FIRST, THEN OTHER LIKELY PRINTERS.")
                    Note("A CLASSIC PRINTER IS PAIRED IN THE PHONE'S BLUETOOTH SETTINGS FIRST, THEN SHOWS HERE.")
                }
            }
            NetworkSection(onAdded = onDone)
        }
    }
}

/** A row of ADD MACHINE that opens a page of its own. */
@Composable
private fun AddRow(label: String, tag: String, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 14.dp).testTag(tag),
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(label, color = MaterialTheme.colorScheme.primary)
        Text("›", color = MaterialTheme.colorScheme.secondary)
    }
    HorizontalDivider(Modifier.padding(horizontal = 16.dp))
}

/** The on-screen machine's name: `THIS TABLET` on a screen at least 600dp wide its short way, else `THIS PHONE`. */
fun thisDevice(context: android.content.Context): String =
    if (context.resources.configuration.smallestScreenWidthDp >= 600) "THIS TABLET" else "THIS PHONE"

/** A device found nearby: its name, the model under it where it is likely a printer, and how it connects. */
@Composable
private fun FoundRow(d: FoundDevice, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 10.dp)
            .testTag("printer-found"),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            val model = PrinterProfile.modelName(d.name)
            Text((model ?: d.name).uppercase(), color = if (d.likely) MaterialTheme.colorScheme.onBackground else MaterialTheme.colorScheme.secondary)
            // With a model name, the caption is the advertised name.
            (if (model != null) d.name.uppercase() else d.match.caption)?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.secondary) }
        }
        Text(d.transport.label, color = MaterialTheme.colorScheme.secondary, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(start = 16.dp))
    }
    HorizontalDivider(Modifier.padding(horizontal = 16.dp))
}

/**
 * ADD MACHINE's NETWORK: a search of this phone's Wi-Fi /24 for TCP 9100, and an address typed
 * in. docs/plans/2026-12-13-network-printers.md.
 */
@Composable
private fun NetworkSection(onAdded: () -> Unit) {
    val context = LocalContext.current
    val printer = remember { Printer.get(context) }
    val printers by printer.printers.collectAsState()
    val found by printer.netFound.collectAsState()
    val searching by printer.netSearching.collectAsState()
    val scope = rememberCoroutineScope()
    var searched by remember { mutableStateOf(false) }
    var noWifi by remember { mutableStateOf(false) }
    var address by remember { mutableStateOf("") }
    var asking by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    // Android 17: the search and ADD reach the local network, which needs its permission.
    val access = rememberLocalNetworkAccess()
    DisposableEffect(Unit) { onDispose { printer.stopNetworkSearch() } }

    SectionLabel("NETWORK")
    TextButton(
        onClick = {
            if (searching) printer.stopNetworkSearch() else access.run {
                noWifi = !printer.searchNetwork()
                searched = !noWifi
            }
        },
        modifier = Modifier.padding(horizontal = 8.dp).testTag("printer-net-search"),
    ) { Text(if (searching) "SEARCHING, TAP TO STOP" else "SEARCH NETWORK") }
    if (noWifi) Note("CONNECT TO WI-FI TO SEARCH.")
    if (access.denied) {
        Note(LocalNetwork.DENIED)
        TextButton(onClick = { access.openSettings() }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("SETTINGS") }
    }
    val fresh = found.filter { f -> printers.none { BackgroundPrinting.sameAddress(it.address, f.address) } }
    for (f in fresh) {
        Row(
            Modifier
                .fillMaxWidth()
                .clickable {
                    printer.addNetwork(f.address, f.profile)
                    onAdded()
                }
                .padding(horizontal = 16.dp, vertical = 12.dp)
                .testTag("printer-net-found"),
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(NetPrinter.nameFor(f.profile))
            Text(if (f.port == NetPrinter.PORT) f.host else f.address, color = MaterialTheme.colorScheme.secondary, style = MaterialTheme.typography.bodySmall)
        }
        HorizontalDivider(Modifier.padding(horizontal = 16.dp))
    }
    if (searched && !searching && fresh.isEmpty()) Note("NOTHING FOUND ON PORT 9100. TRY THE ADDRESS.")
    OutlinedTextField(
        value = address,
        onValueChange = { address = it.trim(); problem = null },
        label = { Text("ADDRESS") },
        placeholder = { Text("10.0.5.35 OR HOST:PORT") },
        singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp).imePadding().testTag("printer-net-address"),
    )
    TextButton(
        onClick = {
            val parsed = NetPrinter.parseAddress(address)
            if (parsed == null) {
                problem = "NOT AN ADDRESS."
                return@TextButton
            }
            val full = NetPrinter.formatAddress(parsed.first, parsed.second)
            if (printers.any { BackgroundPrinting.sameAddress(it.address, full) }) {
                problem = "ALREADY ADDED."
                return@TextButton
            }
            access.run {
            asking = true
            scope.launch {
                val probe = printer.probe(address)
                asking = false
                if (probe == null) problem = "NO PRINTER AT ${full.uppercase()}."
                else if (probe.standard != null) problem = "${full.uppercase()} IS A STANDARD PRINTER (${probe.standard.uppercase()}). FACSIMILE PRINTS ON RECEIPT PRINTERS ONLY."
                else if (!probe.answers) problem = "${full.uppercase()} DID NOT ANSWER AS A RECEIPT PRINTER. FACSIMILE PRINTS ON RECEIPT PRINTERS ONLY."
                else {
                    printer.addNetwork(probe.address, probe.profile)
                    onAdded()
                }
            }
            }
        },
        enabled = address.isNotBlank() && !asking,
        modifier = Modifier.padding(horizontal = 8.dp).testTag("printer-net-add"),
    ) { Text(if (asking) "ASKING" else "ADD") }
    problem?.let { Note(it) }
    Note("A NETWORK PRINTER TAKES ESC/POS ON PORT 9100, AS THE NETUM NT-861 DOES OVER ETHERNET.")
}

/** A network printer's ADDRESS, tapped to change. [save] returns false when the address is refused. */
@Composable
private fun AddressField(address: String, save: (String) -> Boolean) {
    var editing by remember { mutableStateOf(false) }
    var text by remember(address) { mutableStateOf(address) }
    var refused by remember { mutableStateOf(false) }
    if (!editing) {
        Row(
            Modifier.fillMaxWidth().clickable { editing = true }.padding(horizontal = 16.dp, vertical = 10.dp).testTag("machine-address"),
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text("ADDRESS", color = MaterialTheme.colorScheme.secondary)
            Text(address.uppercase(), modifier = Modifier.padding(start = 16.dp))
        }
        return
    }
    OutlinedTextField(
        value = text,
        onValueChange = { text = it.trim(); refused = false },
        label = { Text("ADDRESS") },
        singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
    )
    Row(Modifier.padding(horizontal = 8.dp)) {
        TextButton(onClick = { if (save(text)) editing = false else refused = true }) { Text("SAVE") }
        TextButton(onClick = { text = address; editing = false; refused = false }) { Text("CANCEL") }
    }
    if (refused) Note("NOT AN ADDRESS, OR ANOTHER PRINTER HAS IT.")
}

/** A label and its ON or OFF, tapped to change. */
@Composable
private fun Toggle(label: String, value: Boolean, modifier: Modifier = Modifier, onChange: (Boolean) -> Unit) {
    Row(
        modifier.fillMaxWidth().clickable { onChange(!value) }.padding(horizontal = 16.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(label, color = MaterialTheme.colorScheme.secondary)
        Text(if (value) "ON" else "OFF", color = if (value) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.secondary)
    }
}

@Composable
private fun Field(label: String, value: String, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), horizontalArrangement = Arrangement.SpaceBetween) {
        Text(label, color = MaterialTheme.colorScheme.secondary)
        Text(value, modifier = Modifier.padding(start = 16.dp))
    }
}

/** Under MORE SETTINGS: what CUT, BEEP and STORE THEN PRINT do. Same text as iOS's MachineView.moreSettingsNote. */
internal fun moreSettingsNote(profile: PrinterProfile): String = listOfNotNull(
    "CUT CUTS THE PAPER AFTER EACH FAX.".takeIf { profile.isReceipt },
    "BEEP SOUNDS THE PRINTER AFTER EACH FAX.".takeIf { profile.beeps },
    "STORE THEN PRINT SENDS EACH PART OF THE FAX BEFORE PRINTING IT, SO THE PAPER MOVES WITHOUT STOPPING.".takeIf { profile.storesBands },
).joinToString(" ")

@Composable
private fun Note(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.secondary,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
    )
}
