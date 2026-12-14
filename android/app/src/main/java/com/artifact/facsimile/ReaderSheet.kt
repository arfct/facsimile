package com.artifact.facsimile

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

/** A pair or remove in flight, with what it shows on its button, and what came of it. */
private class ReaderAction {
    var busy by mutableStateOf<String?>(null)
    var error by mutableStateOf<String?>(null)
    var done by mutableStateOf<String?>(null)
}

@Composable
private fun rememberReaderAction(): Pair<ReaderAction, (String, String?, suspend () -> Unit) -> Unit> {
    val scope = rememberCoroutineScope()
    val state = remember { ReaderAction() }
    val run: (String, String?, suspend () -> Unit) -> Unit = { label, finished, action ->
        state.busy = label
        state.error = null
        state.done = null
        scope.launch {
            try {
                action()
                state.done = finished
            } catch (e: ReaderFailure) {
                state.error = e.message
            } finally {
                state.busy = null
            }
        }
    }
    return state to run
}

/**
 * The e-reader: a CrossPoint reader that shows the newest fax as its sleep
 * screen (docs/plans/2026-12-13-reader-pairing.md, "Apps"). The steps to put
 * the plugin on the reader and open it, which shows a QR code for the phone's
 * camera; below them, CODE and PAIR for the code typed in. REMOVE forgets a
 * paired reader. One reader per machine; an unclaimed machine can't pair.
 */
@Composable
fun ReaderSheet(onDone: () -> Unit) {
    val context = LocalContext.current
    val reader = remember { Reader.get(context) }
    val machine = remember { Machine.get(context) }
    val config by machine.config.collectAsState()
    val setUp by reader.isSetUp.collectAsState()
    val uri = LocalUriHandler.current
    val (action, run) = rememberReaderAction()
    var code by remember { mutableStateOf("") }
    val claimed = config?.isRegistered == true
    val pluginUrl = (config?.server ?: Servers.default).trimEnd('/') + Reader.PLUGIN_PATH

    fun pair() {
        if (ReaderCode.normalize(code) == null || action.busy != null) return
        run("PAIRING", PAIRED) {
            reader.pair(code)
            code = ""
        }
    }

    BackHandler(onBack = onDone)
    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().imePadding()) {
        SheetBar(title = "E-READER", leading = "DONE" to onDone, trailing = null)
        Column(Modifier.verticalScroll(rememberScrollState())) {
            Note(
                if (setUp) "PAIRED. THE READER SHOWS THE NEWEST FAX EACH TIME IT SLEEPS."
                else "NO E-READER. A CROSSPOINT READER CAN SHOW THE NEWEST FAX EACH TIME IT SLEEPS.",
            )
            if (!claimed) Text(Reader.SET_UP_FIRST, modifier = Modifier.padding(16.dp).testTag("reader-setup-first"))
            SectionLabel(if (setUp) "PAIR AGAIN" else "ON THE READER")
            Note("1. COPY THE PLUGIN TO /PLUGINS/FACSIMILE/ ON THE READER'S CARD, OVER USB OR THE READER'S FILE TRANSFER PAGE.")
            TextButton(
                onClick = { runCatching { uri.openUri(pluginUrl) } },
                modifier = Modifier.padding(horizontal = 8.dp).testTag("reader-plugin"),
            ) { Text("DOWNLOAD THE PLUGIN") }
            Note("2. SETTINGS > CONNECTIVITY > PLUGINS: ON. SETTINGS > DISPLAY > SLEEP SCREEN: CUSTOM.")
            Note("3. HOME > PLUGINS > FACSIMILE.")
            Note("4. SCAN THE QR CODE WITH THIS PHONE'S CAMERA, OR WRITE THE CODE BELOW IT HERE.")
            if (claimed) {
                OutlinedTextField(
                    value = code,
                    onValueChange = { code = it.uppercase().take(CODE_FIELD_LIMIT) },
                    label = { Text("CODE") },
                    placeholder = { Text("XXXX-XXXX") },
                    singleLine = true,
                    enabled = action.busy == null,
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.Characters,
                        autoCorrectEnabled = false,
                        keyboardType = KeyboardType.Ascii,
                        imeAction = ImeAction.Go,
                    ),
                    keyboardActions = KeyboardActions(onGo = { pair() }),
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).testTag("reader-code"),
                )
                TextButton(
                    onClick = { pair() },
                    enabled = action.busy == null && ReaderCode.normalize(code) != null,
                    modifier = Modifier.padding(horizontal = 8.dp).testTag("reader-pair"),
                ) { Text(if (action.busy == "PAIRING") "PAIRING" else "PAIR") }
            }
            if (setUp) {
                TextButton(
                    onClick = { run("REMOVING", "REMOVED.") { reader.remove() } },
                    enabled = action.busy == null,
                    modifier = Modifier.padding(horizontal = 8.dp).testTag("reader-remove"),
                ) { Text(if (action.busy == "REMOVING") "REMOVING" else "REMOVE") }
            }
            action.error?.let { Text(it, modifier = Modifier.padding(16.dp).testTag("reader-error")) }
            action.done?.let { Note(it) }
        }
    }
}

/**
 * PAIR THIS E-READER?, when a reader's QR code (`https://facsimile.fyi/r/<code>`)
 * opens the app: the code, as the reader shows it, and the machine it pairs
 * with. PAIR approves it, as PAIR on [ReaderSheet] does.
 */
@Composable
fun ReaderPairSheet(code: String, onDone: () -> Unit) {
    val context = LocalContext.current
    val reader = remember { Reader.get(context) }
    val machine = remember { Machine.get(context) }
    val config by machine.config.collectAsState()
    val (action, run) = rememberReaderAction()
    val claimed = config?.isRegistered == true
    val paired = action.done != null

    BackHandler(onBack = onDone)
    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().imePadding()) {
        SheetBar(title = "E-READER", leading = (if (paired) "DONE" else "CANCEL") to onDone, trailing = null)
        Text(
            "PAIR THIS E-READER?",
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 24.dp, bottom = 8.dp).testTag("reader-pair-title"),
        )
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), horizontalArrangement = Arrangement.SpaceBetween) {
            Text("CODE", color = MaterialTheme.colorScheme.secondary)
            Text(ReaderCode.display(code), modifier = Modifier.testTag("reader-pair-code"))
        }
        if (claimed) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                Text("MACHINE", color = MaterialTheme.colorScheme.secondary)
                Text(config?.name?.uppercase().orEmpty(), modifier = Modifier.padding(start = 16.dp).testTag("reader-pair-machine"))
            }
            Note("THE READER WILL SHOW THIS MACHINE'S NEWEST FAX EACH TIME IT SLEEPS. IT REPLACES ANY OTHER READER.")
        } else {
            Text(Reader.SET_UP_FIRST, modifier = Modifier.padding(16.dp).testTag("reader-setup-first"))
        }
        if (claimed && !paired) {
            Row(Modifier.fillMaxWidth().padding(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedButton(onClick = onDone, enabled = action.busy == null, modifier = Modifier.weight(1f)) { Text("CANCEL") }
                Button(
                    onClick = { run("PAIRING", PAIRED) { reader.pair(code) } },
                    enabled = action.busy == null,
                    colors = ButtonDefaults.buttonColors(containerColor = Palette.ink, contentColor = Palette.paper),
                    modifier = Modifier.weight(1f).testTag("reader-pair-confirm"),
                ) { Text(if (action.busy == "PAIRING") "PAIRING" else "PAIR") }
            }
        }
        action.error?.let { Text(it, modifier = Modifier.padding(16.dp).testTag("reader-error")) }
        action.done?.let { Note(it) }
    }
}

private const val PAIRED = "PAIRED. THE NEXT SLEEP SHOWS THE NEWEST FAX."

/** Room for a code typed with spaces and a hyphen. */
private const val CODE_FIELD_LIMIT = 12

@Composable
private fun Note(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.secondary,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
    )
}
