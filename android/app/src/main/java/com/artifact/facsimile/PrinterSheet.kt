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
import androidx.compose.foundation.rememberScrollState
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

/**
 * The printers: each added printer with its model, kind and status, an ON/OFF switch, a test
 * sheet and REMOVE; ADD A PRINTER scans for another. Low Energy printers are found by scanning;
 * a Classic printer is paired in the phone's Bluetooth settings first and then listed here.
 * Adding a printer also asks the system to make it a companion device, which turns background
 * printing on for it (see [PrinterCompanion]).
 */
@Composable
fun PrinterSheet(onDone: () -> Unit) {
    val context = LocalContext.current
    val printer = remember { Printer.get(context) }
    val printers by printer.printers.collectAsState()
    val statuses by printer.statuses.collectAsState()
    val found by printer.found.collectAsState()
    val scanning by printer.scanning.collectAsState()
    val scope = rememberCoroutineScope()
    // Bumped when a permission or Bluetooth answer comes back, to read them again.
    var asked by remember { mutableIntStateOf(0) }
    val allowed = remember(asked) { printer.hasPermission() }
    val on = remember(asked) { printer.isBluetoothOn }
    var scanned by remember { mutableStateOf(false) }
    val companion = remember { PrinterCompanion.get(context) }
    val associated by companion.associated.collectAsState()
    // Connect once the companion dialog is answered: a printer that is connected stops advertising, and the dialog looks for it.
    var connectAfter by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(printers.map { it.address }) { companion.refresh(printers) }

    fun answered(@Suppress("UNUSED_PARAMETER") ok: Boolean) {
        connectAfter?.let(printer::connectLater)
        connectAfter = null
    }

    val companionDialog = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { r ->
        answered(companion.onDialogResult(r.resultCode, printer.printers.value))
    }

    fun turnOnBackground(p: SavedPrinter, thenConnect: Boolean) {
        connectAfter = if (thenConnect) p.address else null
        // A printer held connected does not advertise, and the system's dialog would not find it.
        if (!thenConnect) printer.release(p.address)
        companion.associate(p, launch = { companionDialog.launch(IntentSenderRequest.Builder(it).build()) }, done = ::answered)
    }

    fun add(d: FoundDevice) {
        if (!companion.isSupported) {
            printer.add(d)
            return
        }
        turnOnBackground(printer.add(d, connect = false), thenConnect = true)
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
        SheetBar(title = "PRINTER", leading = "DONE" to onDone, trailing = null)
        Column(Modifier.verticalScroll(rememberScrollState())) {
            if (printers.isEmpty()) {
                Note("NO PRINTER. A RECEIPT PRINTER PRINTS EACH FAX AS IT COMES IN.")
            } else if (printers.size > 1) {
                Note("EACH FAX PRINTS ON EVERY PRINTER THAT IS ON.")
            }
            printers.forEachIndexed { i, p ->
                val status = statuses[p.address.uppercase()] ?: PrinterStatus()
                val busy = status.phase == PrinterStatus.Phase.CONNECTING || status.phase == PrinterStatus.Phase.PRINTING
                val waiting = printer.waitingFor(p.address).size
                val background = p.address.uppercase() in associated
                SectionLabel(p.name.uppercase(), Modifier.testTag("printer-$i"))
                Toggle("PRINTS FAXES", p.enabled, Modifier.testTag("printer-$i-on")) { printer.setEnabled(p.address, it) }
                Field("MODEL", p.profile.label)
                Field("CONNECTION", p.transport.label)
                Field("KIND", p.dialect?.label ?: "NOT KNOWN YET")
                Field(
                    "STATUS",
                    if (!p.enabled) "OFF" else if (waiting > 0 && status.phase != PrinterStatus.Phase.FAILED) "${status.label}, $waiting WAITING" else status.label,
                    Modifier.testTag("printer-$i-status"),
                )
                Field("IN THE BACKGROUND", BackgroundPrinting.label(companion.isSupported, background), Modifier.testTag("printer-$i-background"))
                if (p.profile.storesBands) {
                    Toggle("STORE THEN PRINT", p.storeBands, Modifier.testTag("printer-$i-bands")) { printer.setStoreBands(p.address, it) }
                }
                Row(Modifier.padding(horizontal = 8.dp)) {
                    TextButton(onClick = { scope.launch { printer.connect(p.address) } }, enabled = !busy && p.enabled) { Text("CONNECT") }
                    TextButton(onClick = { scope.launch { printer.printTestSheet(p.address) } }, enabled = !busy) { Text("PRINT TEST SHEET") }
                    TextButton(onClick = { printer.remove(p.address) }, enabled = !busy, modifier = Modifier.testTag("printer-$i-remove")) { Text("REMOVE") }
                }
                if (companion.isSupported && !background && p.enabled) {
                    TextButton(
                        onClick = { turnOnBackground(p, thenConnect = false) },
                        enabled = !busy,
                        modifier = Modifier.padding(horizontal = 8.dp).testTag("printer-$i-background-on"),
                    ) { Text("TURN ON BACKGROUND PRINTING") }
                }
            }
            if (companion.isSupported && printers.any { it.enabled && it.address.uppercase() !in associated }) {
                Note("WITH IT ON, A FAX THAT CAME WHILE THE APP WAS CLOSED PRINTS WHEN THE PRINTER IS SWITCHED ON NEARBY. THE PHONE ASKS TO FIND THE PRINTER: SWITCH IT ON FIRST.")
            }

            SectionLabel(if (printers.isEmpty()) "NEARBY" else "ADD A PRINTER")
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
                    for (d in fresh) {
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .clickable { add(d) }
                                .padding(horizontal = 16.dp, vertical = 12.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(d.name.uppercase())
                            Text(
                                if (d.likely) "${d.transport.label}, PRINTER" else d.transport.label,
                                color = MaterialTheme.colorScheme.secondary,
                                style = MaterialTheme.typography.bodySmall,
                            )
                        }
                        HorizontalDivider(Modifier.padding(horizontal = 16.dp))
                    }
                    if (allowed && on && !scanning && fresh.isEmpty() && scanned) Note("NOTHING FOUND. IS THE PRINTER ON?")
                    Note("A CLASSIC PRINTER IS PAIRED IN THE PHONE'S BLUETOOTH SETTINGS FIRST, THEN SHOWS HERE.")
                }
            }
        }
    }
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

@Composable
private fun Note(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.secondary,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
    )
}
