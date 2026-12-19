package com.artifact.facsimile

import android.bluetooth.BluetoothAdapter
import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException

/**
 * MYSELF's device list (docs/plans/2026-12-19-print-to-myself.md, Decision 2): THIS PHONE (ON
 * SCREEN and each printer in MACHINES, on or off), OTHER MACHINES (the account's, from the
 * server) and NEARBY (printers the Bluetooth scan and the network search find while the list is
 * open, clearly printers and not yet in MACHINES). The scan and the search stop when it closes.
 */
@Composable
fun SelfDeviceList(machine: Machine, onPick: (SelfTarget) -> Unit, onBack: () -> Unit) {
    val context = LocalContext.current
    val printer = remember { Printer.get(context) }
    val config by machine.config.collectAsState()
    val printers by printer.printers.collectAsState()
    val default by printer.defaultMachine.collectAsState()
    val found by printer.found.collectAsState()
    val netFound by printer.netFound.collectAsState()
    val scanning by printer.scanning.collectAsState()
    val searching by printer.netSearching.collectAsState()
    val debugNearby = BuildConfig.DEBUG && printer.debugNearby
    BackHandler(onBack = onBack)

    // OTHER MACHINES: null while asking, empty when there are none or the server cannot be reached.
    var others by remember { mutableStateOf<List<AccountMachine>?>(null) }
    var othersFailed by remember { mutableStateOf(false) }
    LaunchedEffect(config?.token) {
        val fake = if (BuildConfig.DEBUG) DebugHooks.accountMachines else null
        val c = config
        others = when {
            fake != null -> fake
            c == null || !c.isRegistered -> emptyList()
            else -> try {
                ApiClient(c.server, c.token).accountMachines()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                logError(Tag.SHARE, "Account machines: ${e.message}")
                othersFailed = true
                emptyList()
            }
        }
    }

    // NEARBY: the scan runs at once where Bluetooth is allowed and on; otherwise SCAN asks, as ADD MACHINE does.
    var asked by remember { mutableIntStateOf(0) }
    val allowed = remember(asked) { printer.hasPermission() }
    val on = remember(asked) { printer.isBluetoothOn }
    val turnOn = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        asked++
        if (printer.isBluetoothOn) printer.startScan()
    }
    val permissions = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        asked++
        if (printer.hasPermission()) {
            if (printer.isBluetoothOn) printer.startScan() else turnOn.launch(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE))
        }
    }
    fun scan() {
        when {
            !printer.hasPermission() -> permissions.launch(Printer.PERMISSIONS)
            !printer.isBluetoothOn -> turnOn.launch(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE))
            else -> printer.startScan()
        }
    }
    val access = rememberLocalNetworkAccess()
    var noWifi by remember { mutableStateOf(false) }
    DisposableEffect(Unit) {
        if (!debugNearby) {
            if (printer.hasBluetooth && printer.hasPermission() && printer.isBluetoothOn) printer.startScan()
            if (LocalNetwork.isGranted(context)) noWifi = !printer.searchNetwork()
        }
        onDispose {
            printer.stopScan()
            printer.stopNetworkSearch()
        }
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding()) {
        SheetBar(title = Recipient.MYSELF_NAME.uppercase(), leading = "BACK" to onBack, trailing = null)
        Column(Modifier.verticalScroll(rememberScrollState())) {
            SectionLabel(thisDevice(context))
            DeviceRow("ON SCREEN", if (default == null) "KEPT ON THE ROLL. DEFAULT" else "KEPT ON THE ROLL", "self-on-screen") {
                onPick(SelfTarget.OnScreen)
            }
            for (p in printers) {
                val caption = listOfNotNull(
                    p.profile.label,
                    p.transport.label,
                    if (!p.enabled) "OFF" else null,
                    if (printer.isDefault(p.address)) "DEFAULT" else null,
                ).joinToString(". ")
                DeviceRow(p.displayName.uppercase(), caption, "self-printer") { onPick(SelfTarget.Saved(p.address, p.displayName)) }
            }

            val list = others
            if (list == null) {
                SectionLabel("OTHER MACHINES")
                Note("ASKING THE SERVER.")
            } else if (list.isNotEmpty() || othersFailed) {
                SectionLabel("OTHER MACHINES")
                if (othersFailed) Note("COULD NOT REACH THE SERVER.")
                for (m in list) {
                    DeviceRow(m.name.uppercase(), m.kind?.uppercase(), "self-machine") { onPick(SelfTarget.Remote(m.id, m.name)) }
                }
            }

            SectionLabel("NEARBY")
            val ble = SelfDevices.nearbyBluetooth(found, printers)
            val net = SelfDevices.nearbyNetwork(netFound, printers)
            for (d in ble) {
                val title = (PrinterProfile.modelName(d.name) ?: d.name).uppercase()
                // The advertised name, where it is not the title, then the model it prints as.
                val caption = listOfNotNull(
                    d.name.uppercase().takeIf { it != title },
                    d.match.caption?.takeIf { d.match.rank != PrinterMatch.Rank.MODEL },
                    d.transport.label,
                ).joinToString(". ")
                DeviceRow(title, caption, "self-nearby") { onPick(SelfTarget.NearbyBluetooth(d)) }
            }
            for (p in net) {
                val host = if (p.port == NetPrinter.PORT) p.host else p.address
                DeviceRow(NetPrinter.nameFor(p.profile).uppercase(), "$host. ${PrinterTransport.NETWORK.label}", "self-nearby") {
                    onPick(SelfTarget.NearbyNetwork(p))
                }
            }
            if (!debugNearby) {
                if (printer.hasBluetooth && !scanning && (!allowed || !on)) {
                    TextButton(onClick = { scan() }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("SCAN BLUETOOTH") }
                }
                if (!searching && !LocalNetwork.isGranted(context)) {
                    TextButton(onClick = { access.run { noWifi = !printer.searchNetwork() } }, modifier = Modifier.padding(horizontal = 8.dp)) {
                        Text("SEARCH NETWORK")
                    }
                }
                if (access.denied) Note(LocalNetwork.DENIED)
                if (noWifi) Note("CONNECT TO WI-FI TO SEARCH THE NETWORK.")
            }
            when {
                scanning || searching -> Note("LOOKING FOR PRINTERS.")
                ble.isEmpty() && net.isEmpty() -> Note("NO NEW PRINTER FOUND.")
            }
            Note("A PRINTER FOUND NEARBY JOINS MACHINES SWITCHED OFF: IT PRINTS THIS AND NOTHING ELSE UNTIL IT IS TURNED ON.")
        }
    }
}

@Composable
private fun DeviceRow(name: String, caption: String?, tag: String, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 8.dp)
            .testTag(tag),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(name, fontWeight = FontWeight.SemiBold)
            caption?.takeIf { it.isNotEmpty() }?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.secondary)
            }
        }
    }
    HorizontalDivider(Modifier.padding(start = 16.dp))
}

@Composable
private fun Note(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.secondary,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
    )
}
