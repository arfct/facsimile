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
 * screen. INSTALL puts the plugin on the reader over its File Transfer
 * server; REMOVE forgets it. One reader per machine.
 */
@Composable
fun ReaderSheet(onDone: () -> Unit) {
    val context = LocalContext.current
    val reader = remember { Reader.get(context) }
    val setUp by reader.isSetUp.collectAsState()
    val scope = rememberCoroutineScope()
    var host by remember { mutableStateOf(reader.host) }
    var busy by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var done by remember { mutableStateOf<String?>(null) }

    fun run(label: String, finished: String, action: suspend () -> Unit) {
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
                onValueChange = { host = it },
                label = { Text("ADDRESS") },
                singleLine = true,
                enabled = busy == null,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).testTag("reader-host"),
            )
            // network_security_config.xml allows plain HTTP to this name only.
            Note("ONLY ${Reader.DEFAULT_HOST.uppercase()} WORKS FOR NOW, NOT AN IP ADDRESS.")
            TextButton(
                onClick = { run("INSTALLING", "INSTALLED. THE NEXT SLEEP SHOWS THE NEWEST FAX.") { reader.install(host) } },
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
            error?.let { Text(it, modifier = Modifier.padding(16.dp).testTag("reader-error")) }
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
