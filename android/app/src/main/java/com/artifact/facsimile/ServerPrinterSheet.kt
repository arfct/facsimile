package com.artifact.facsimile

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

/**
 * ADD BY SERVER ([id] null): says what it does, then claims the printer and shows its page. A
 * printer by server's page ([id]): its status, what to type into its Web Config page, the
 * duplicate offer (decision 11), and REMOVE. docs/plans/2026-12-20-epson-server-direct-print.md.
 */
@Composable
fun ServerPrinterSheet(machine: Machine, id: String?, onDone: () -> Unit) {
    val context = LocalContext.current
    val printers = remember { ServerPrinters.get(context) }
    val list by printers.list.collectAsState()
    val seen by printers.seen.collectAsState()
    val config by machine.config.collectAsState()
    val scope = rememberCoroutineScope()
    var shown by remember { mutableStateOf(id) }
    var adding by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    BackHandler(onBack = onDone)
    LaunchedEffect(shown) { printers.refresh(config) }

    val p = shown?.let { s -> list.firstOrNull { it.id == s } }
    // Removed: back to the list.
    if (shown != null && p == null) {
        LaunchedEffect(Unit) { onDone() }
        return
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding()) {
        SheetBar(title = p?.name ?: "ADD BY SERVER", leading = (if (p == null) "CANCEL" else "DONE") to onDone, trailing = null)
        Column(Modifier.verticalScroll(rememberScrollState())) {
            if (p == null) {
                SpNote(ServerPrinterSetup.EXPLANATION)
                TextButton(
                    onClick = {
                        adding = true
                        problem = null
                        scope.launch {
                            try {
                                shown = printers.claim(config).id
                            } catch (e: ServerPrinterFailure) {
                                problem = e.message
                            } finally {
                                adding = false
                            }
                        }
                    },
                    enabled = !adding,
                    modifier = Modifier.padding(horizontal = 8.dp).testTag("server-printer-confirm"),
                ) { Text(if (adding) "ADDING" else "ADD EPSON TM-M30III") }
                problem?.let { SpNote(it, Modifier.testTag("server-printer-error")) }
                return@Column
            }
            ServerPrinterPage(p, seen[p.id], justAdded = id == null) {
                printers.remove(p.id)
                onDone()
            }
        }
    }
}

@Composable
private fun ServerPrinterPage(p: ServerPrinter, seen: String?, justAdded: Boolean, onRemove: () -> Unit) {
    val context = LocalContext.current
    val printer = remember { Printer.get(context) }
    val local by printer.printers.collectAsState()
    val default by printer.defaultMachine.collectAsState()
    var copied by remember { mutableStateOf<String?>(null) }
    var stopped by remember { mutableStateOf(false) }

    SpField("CONNECTION", "BY SERVER")
    SpField("STATUS", ServerPrinterSetup.status(seen), Modifier.testTag("server-printer-status"))
    SpNote(if (justAdded) "ADDED. NOW SET UP THE PRINTER." else "IT PRINTS EVERY FAX TO THIS ACCOUNT, WITHOUT THIS PHONE.")

    val duplicates = ServerPrinterSetup.duplicates(local, default)
    if (duplicates.isNotEmpty() && !stopped) {
        SpNote(ServerPrinterSetup.DUPLICATE_NOTE)
        TextButton(
            onClick = {
                for (d in duplicates) {
                    if (PrinterBook.isDefault(d, default)) printer.setDefault(null)
                    printer.setEnabled(d.address, false)
                }
                stopped = true
            },
            modifier = Modifier.padding(horizontal = 8.dp).testTag("server-printer-stop-local"),
        ) { Text("STOP PRINTING FROM THIS PHONE") }
    }

    SectionLabel("SERVER DIRECT PRINT")
    fun copy(key: String, value: String) {
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.setPrimaryClip(ClipData.newPlainText(key, value))
        copied = key
    }
    CopyRow("URL", ServerPrinterSetup.url(p.server), copied == "url") { copy("url", it) }
    CopyRow("ID", p.epsonId, copied == "id") { copy("id", it) }
    SpField("INTERVAL", "${ServerPrinterSetup.INTERVAL}")
    SpField("SERVER AUTHENTICATION", "ON")
    SpNote("THE ID IS THE PRINTER'S KEY TO THIS ACCOUNT. KEEP IT TO YOURSELF.")

    SectionLabel("ON THE PRINTER")
    ServerPrinterSetup.STEPS.forEachIndexed { i, step ->
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)) {
            Text("${i + 1}.", color = MaterialTheme.colorScheme.secondary, style = MaterialTheme.typography.bodySmall, modifier = Modifier.width(24.dp))
            Text(step, style = MaterialTheme.typography.bodySmall)
        }
    }

    TextButton(onClick = onRemove, modifier = Modifier.padding(horizontal = 8.dp, vertical = 8.dp).testTag("server-printer-remove")) { Text("REMOVE") }
    SpNote("REMOVES IT FROM THIS PHONE ONLY. IT STAYS ON THE ACCOUNT AND KEEPS PRINTING UNTIL SERVER DIRECT PRINT IS TURNED OFF ON THE PRINTER.")
}

@Composable
private fun CopyRow(label: String, value: String, copied: Boolean, onCopy: (String) -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(label, color = MaterialTheme.colorScheme.secondary, modifier = Modifier.weight(1f))
            TextButton(onClick = { onCopy(value) }, modifier = Modifier.testTag("server-printer-copy-${label.lowercase()}")) {
                Text(if (copied) "COPIED" else "COPY")
            }
        }
        SelectionContainer { Text(value, modifier = Modifier.testTag("server-printer-${label.lowercase()}")) }
    }
    HorizontalDivider(Modifier.padding(horizontal = 16.dp))
}

@Composable
private fun SpField(label: String, value: String, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
        Text(label, color = MaterialTheme.colorScheme.secondary, modifier = Modifier.weight(1f))
        Text(value, modifier = Modifier.padding(start = 16.dp))
    }
}

@Composable
private fun SpNote(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.secondary,
        modifier = modifier.padding(horizontal = 16.dp, vertical = 8.dp),
    )
}
