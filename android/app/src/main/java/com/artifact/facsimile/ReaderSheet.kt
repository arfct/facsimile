package com.artifact.facsimile

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

/**
 * The e-reader: a CrossPoint reader that shows the newest fax as its sleep
 * screen. Opening the sheet asks for local network access and looks for a
 * reader in File Transfer (FIND READER again by hand); INSTALL puts the
 * plugin on the reader at ADDRESS; REMOVE forgets it. One reader per machine.
 */
@Composable
fun ReaderSheet(onDone: () -> Unit) {
    val context = LocalContext.current
    val reader = remember { Reader.get(context) }
    val setUp by reader.isSetUp.collectAsState()
    val scope = rememberCoroutineScope()
    val access = rememberLocalNetworkAccess()
    var host by remember { mutableStateOf(if (reader.isSetUp.value) reader.host else "") }
    var edited by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var done by remember { mutableStateOf<String?>(null) }
    var found by remember { mutableStateOf<String?>(null) }

    fun run(label: String, finished: String?, action: suspend () -> Unit) {
        busy = label
        error = null
        done = null
        scope.launch {
            try {
                action()
                done = finished
            } catch (e: ReaderFailure) {
                error = e.message
            } finally {
                busy = null
            }
        }
    }

    fun find() = access.run {
        found = null
        run("FINDING", null) {
            val readers = reader.discover()
            val first = readers.firstOrNull()
            if (first == null) {
                found = "NO READER FOUND. IS FILE TRANSFER OPEN? WRITE THE ADDRESS ON THE READER'S SCREEN."
            } else {
                if (!edited || host.isBlank()) host = first.host
                found = if (readers.size == 1) "FOUND A READER AT ${first.host.uppercase()}."
                else "FOUND ${readers.size} READERS: ${readers.joinToString { it.host }.uppercase()}."
            }
        }
    }

    // Looks for a reader as the sheet opens, asking for local network access first.
    LaunchedEffect(Unit) { find() }

    BackHandler(onBack = onDone)
    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().imePadding()) {
        SheetBar(title = "E-READER", leading = "DONE" to onDone, trailing = null)
        Column(Modifier.verticalScroll(rememberScrollState())) {
            Note(
                if (setUp) "SET UP. THE READER SHOWS THE NEWEST FAX EACH TIME IT SLEEPS."
                else "NO E-READER. A CROSSPOINT READER CAN SHOW THE NEWEST FAX EACH TIME IT SLEEPS.",
            )
            SectionLabel(if (setUp) "INSTALL AGAIN" else "ON THE READER")
            Note("1. SETTINGS > CONNECTIVITY > PLUGINS: ON.")
            Note("2. SETTINGS > DISPLAY > SLEEP SCREEN: CUSTOM.")
            Note("3. OPEN FILE TRANSFER, ON THIS PHONE'S WI-FI NETWORK.")
            OutlinedTextField(
                value = host,
                onValueChange = { host = it; edited = true },
                label = { Text("ADDRESS") },
                placeholder = { Text("10.0.5.20") },
                singleLine = true,
                enabled = busy == null,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).testTag("reader-host"),
            )
            Note("THE ADDRESS IS ON THE READER'S FILE TRANSFER SCREEN.")
            TextButton(
                onClick = { find() },
                enabled = busy == null,
                modifier = Modifier.padding(horizontal = 8.dp).testTag("reader-find"),
            ) { Text(if (busy == "FINDING") "FINDING" else "FIND READER") }
            found?.let { Note(it) }
            TextButton(
                onClick = { access.run { run("INSTALLING", "INSTALLED. THE NEXT SLEEP SHOWS THE NEWEST FAX.") { reader.install(host) } } },
                enabled = busy == null && host.isNotBlank(),
                modifier = Modifier.padding(horizontal = 8.dp).testTag("reader-install"),
            ) { Text(if (busy == "INSTALLING") "INSTALLING" else "INSTALL") }
            if (setUp) {
                TextButton(
                    onClick = { run("REMOVING", "REMOVED.") { reader.remove() } },
                    enabled = busy == null,
                    modifier = Modifier.padding(horizontal = 8.dp).testTag("reader-remove"),
                ) { Text(if (busy == "REMOVING") "REMOVING" else "REMOVE") }
            }
            if (access.denied) {
                Text(LocalNetwork.DENIED, modifier = Modifier.padding(16.dp).testTag("reader-denied"))
                TextButton(onClick = { access.openSettings() }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("SETTINGS") }
            }
            error?.let { if (!(access.denied && it == LocalNetwork.DENIED)) Text(it, modifier = Modifier.padding(16.dp).testTag("reader-error")) }
            done?.let { Note(it) }
        }
    }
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
