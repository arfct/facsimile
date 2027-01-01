package com.artifact.facsimile

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentType
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * The account's addresses, in FAX NUMBER (docs/plans/2026-12-14-linked-numbers.md, "Apps"):
 * each in full, the default marked, then ADD FAX NUMBER. Tapping one opens its page ([NumberSheet]).
 * Before the server has answered the account, the number claimed alone.
 */
@Composable
fun NumbersSection(config: MachineConfig, enabled: Boolean, onOpen: (String) -> Unit, onAdd: () -> Unit) {
    val numbers = Numbers.shown(config)
    SectionLabel("FAX NUMBERS")
    numbers.forEachIndexed { i, n ->
        Row(
            Modifier
                .fillMaxWidth()
                .clickable(enabled = enabled) { onOpen(n.number) }
                .padding(horizontal = 16.dp, vertical = 14.dp)
                .testTag("number-$i"),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // The whole number or address, wrapped when long, never cut short.
            Text(PhoneNumber.display(n.number), softWrap = true, modifier = Modifier.weight(1f))
            if (n.isDefault) Text("DEFAULT", color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelMedium)
            Text("›", color = MaterialTheme.colorScheme.secondary)
        }
        HorizontalDivider(Modifier.padding(horizontal = 16.dp))
    }
    Row(
        Modifier.fillMaxWidth().clickable(enabled = enabled, onClick = onAdd).padding(horizontal = 16.dp, vertical = 14.dp).testTag("number-add"),
    ) { Text("ADD FAX NUMBER", color = MaterialTheme.colorScheme.primary) }
    HorizontalDivider(Modifier.padding(horizontal = 16.dp))
}

/** Pure choices for the FAX NUMBERS section, tested. */
object Numbers {
    /** The rows: the account's addresses, or the number claimed alone as the default when the account is not known. */
    fun shown(config: MachineConfig): List<LinkedNumber> =
        config.account?.numbers ?: listOf(LinkedNumber(config.number, config.handle, true))

    /** Whether an address's page offers REMOVE: not on the only one. */
    fun canRemove(config: MachineConfig): Boolean = shown(config).size > 1
}

/** One address's page: the DEFAULT switch and REMOVE (not on the only one, asked first). */
@Composable
fun NumberSheet(machine: Machine, number: String, onDone: () -> Unit) {
    val config by machine.config.collectAsState()
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var confirming by remember { mutableStateOf(false) }
    BackHandler(onBack = onDone)

    val c = config
    val n = c?.let { Numbers.shown(it) }?.firstOrNull { it.number == number }
    // Removed, or the machine forgotten: back to FAX NUMBER.
    if (c == null || n == null) {
        LaunchedEffect(Unit) { onDone() }
        return
    }

    fun change(block: suspend () -> Unit, after: () -> Unit = {}) {
        busy = true
        error = null
        scope.launch {
            try {
                block()
                after()
            } catch (e: AccountFailure) {
                error = e.message
            } finally {
                busy = false
            }
        }
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding()) {
        SheetBar(title = "NUMBER", leading = "DONE" to onDone, trailing = null)
        Column(Modifier.verticalScroll(rememberScrollState())) {
            NumberField("NUMBER", PhoneNumber.display(n.number), Modifier.testTag("number-number"))
            n.handle?.let { NumberField("HANDLE", it) }
            // An account always has a default, so it is turned off only by turning another number's on.
            SwitchRow(
                "DEFAULT",
                "TO CHANGE IT, MAKE ANOTHER NUMBER THE DEFAULT.".takeIf { n.isDefault && Numbers.canRemove(c) },
                n.isDefault, !busy && !n.isDefault, "number-default",
            ) { on -> if (on) change({ machine.makeDefault(n.number) }) }
            if (Numbers.canRemove(c)) {
                TextButton(
                    onClick = { confirming = true },
                    enabled = !busy,
                    modifier = Modifier.padding(horizontal = 8.dp).testTag("number-remove"),
                ) { Text("REMOVE") }
            }
            error?.let { Text(it, modifier = Modifier.padding(16.dp).testTag("number-error")) }
        }
    }
    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text("REMOVE ${PhoneNumber.display(n.number).uppercase()}?", style = MaterialTheme.typography.titleMedium) },
            text = { Text("FAXES TO IT STOP COMING OUT HERE.") },
            confirmButton = {
                TextButton(
                    onClick = { confirming = false; change({ machine.removeNumber(n.number) }, onDone) },
                    modifier = Modifier.testTag("number-remove-confirm"),
                ) { Text("REMOVE") }
            },
            dismissButton = { TextButton(onClick = { confirming = false }) { Text("KEEP") } },
        )
    }
}

/**
 * ADD FAX NUMBER: a fax number or address, VERIFY; then the code sent to it and ADD. The same
 * field, checks, resend clock and errors as the claim in [SetupSheet].
 */
@Composable
fun AddNumberSheet(machine: Machine, onDone: () -> Unit) {
    val scope = rememberCoroutineScope()
    var number by remember { mutableStateOf("") }
    var sentTo by remember { mutableStateOf<String?>(null) }
    var code by remember { mutableStateOf("") }
    var clock by remember { mutableStateOf(ResendClock()) }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val codeFocus = remember { FocusRequester() }

    LaunchedEffect(sentTo, clock) {
        while (sentTo != null && !clock.canResend(System.currentTimeMillis())) {
            now = System.currentTimeMillis()
            delay(250)
        }
        now = System.currentTimeMillis()
    }

    fun sendCode() {
        busy = true
        error = null
        scope.launch {
            try {
                sentTo = machine.requestLinkCode(number)
                clock = ResendClock(System.currentTimeMillis())
                code = ""
            } catch (e: AccountFailure) {
                error = e.message
            } finally {
                busy = false
            }
        }
    }

    fun add(to: String) {
        busy = true
        error = null
        scope.launch {
            try {
                machine.linkNumber(to, code)
                onDone()
            } catch (e: AccountFailure) {
                error = e.message
            } finally {
                busy = false
            }
        }
    }

    fun back() {
        if (sentTo != null) {
            sentTo = null
            code = ""
            error = null
        } else {
            onDone()
        }
    }
    BackHandler(onBack = ::back)

    val to = sentTo
    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().imePadding()) {
        SheetBar(
            title = "ADD FAX NUMBER",
            leading = "CANCEL" to onDone,
            trailing = null,
        )
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
            if (to == null) {
                Row(Modifier.fillMaxWidth().padding(top = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    OutlinedTextField(
                        value = number,
                        onValueChange = { number = it },
                        label = { Text("FAX NO.") },
                        singleLine = true,
                        keyboardOptions = FaxNumberKeyboard,
                        modifier = Modifier.weight(1f).testTag("add-number-number"),
                    )
                    TextButton(
                        onClick = ::sendCode,
                        enabled = !busy && number.isNotBlank(),
                        modifier = Modifier.padding(start = 8.dp, top = 8.dp).testTag("add-number-verify"),
                    ) { Text(if (busy) "SENDING" else "VERIFY") }
                }
                Text(
                    "YOU CAN RECEIVE FAXES AT ANY PHONE NUMBER OR EMAIL",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.secondary,
                    modifier = Modifier.padding(top = 6.dp),
                )
            } else {
                CodeField(code, { code = it }, codeFocus, "add-number-code", if (busy) "ADDING" else "ADD", "add-number-add", enabled = !busy) { add(to) }
                Text(
                    CodeEntry.sentNote(to),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.secondary,
                    modifier = Modifier.padding(top = 6.dp),
                )
                TextButton(
                    onClick = ::sendCode,
                    enabled = !busy && clock.canResend(now),
                    modifier = Modifier.padding(top = 12.dp).testTag("add-number-send-again"),
                ) { Text(clock.label(now)) }
                LaunchedEffect(to) { runCatching { codeFocus.requestFocus() } }
            }
            error?.let { Text(it, modifier = Modifier.padding(vertical = 16.dp).testTag("add-number-error")) }
        }
    }
}

/**
 * The CODE field with its button ([label]: ADD, CLAIM) beside it. The button is not in the bar:
 * the notification of the text with the code covers it there.
 */
@Composable
fun CodeField(
    code: String,
    onCode: (String) -> Unit,
    focus: FocusRequester,
    tag: String,
    label: String,
    buttonTag: String,
    enabled: Boolean,
    onSubmit: () -> Unit,
) {
    Row(Modifier.fillMaxWidth().padding(top = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        OutlinedTextField(
            value = code,
            onValueChange = { onCode(CodeEntry.clean(it)) },
            label = { Text("CODE") },
            singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword, autoCorrectEnabled = false),
            modifier = Modifier
                .weight(1f)
                .focusRequester(focus)
                // Offers the code from the text message where the keyboard can (no SMS permission).
                .semantics { contentType = ContentType.SmsOtpCode }
                .testTag(tag),
        )
        TextButton(
            onClick = onSubmit,
            enabled = enabled && CodeEntry.isComplete(code),
            modifier = Modifier.padding(start = 8.dp, top = 8.dp).testTag(buttonTag),
        ) { Text(label) }
    }
}

@Composable
private fun NumberField(label: String, value: String, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        Text(label, color = MaterialTheme.colorScheme.secondary)
        Text(value, textAlign = TextAlign.End, softWrap = true, modifier = Modifier.weight(1f))
    }
}
