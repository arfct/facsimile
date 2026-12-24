package com.artifact.facsimile

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Switch
import androidx.compose.ui.semantics.Role
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.material3.TextButton
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentType
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * FAX NUMBER: one sheet, two steps. First the machine's name and FAX NO., and
 * VERIFY beside the number; then the code sent to it and CLAIM. The server is
 * not shown: it is the default, or a debug extra's. Once claimed, the account's NUMBERS
 * ([NumbersSection]), then the MACHINES a fax comes out on ([MachinesSection]). As SetupView on iOS.
 */
@Composable
fun SetupSheet(
    machine: Machine,
    onMachine: (String?) -> Unit,
    onAddMachine: () -> Unit,
    onReader: () -> Unit,
    onNumber: (String) -> Unit = {},
    onAddNumber: () -> Unit = {},
    onServerPrinter: (String?) -> Unit = {},
    onNotifications: (Boolean) -> Unit = {},
    onDone: () -> Unit,
) {
    val config by machine.config.collectAsState()
    val scope = rememberCoroutineScope()
    var name by remember(config) { mutableStateOf(config?.name.orEmpty()) }
    var number by remember(config) { mutableStateOf(config?.number?.let(PhoneNumber::display).orEmpty()) }
    // Not shown: the saved machine's, or the default.
    val server = remember(config) { config?.server ?: Servers.default }
    // Null on step 1; on step 2 the number (E.164) or address the code was sent to.
    var sentTo by remember { mutableStateOf<String?>(null) }
    var code by remember { mutableStateOf("") }
    var clock by remember { mutableStateOf(ResendClock()) }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val needsSetup = config?.isRegistered != true
    val reader by Reader.get(androidx.compose.ui.platform.LocalContext.current).isSetUp.collectAsState()
    val codeFocus = remember { FocusRequester() }

    // The account's addresses, read again each time FAX NUMBER opens.
    LaunchedEffect(needsSetup) { if (!needsSetup) machine.refreshAccount() }

    // SEND AGAIN counts down while step 2 shows.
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
                val sent = machine.requestCode(number, server.trim())
                if (!sent.codeRequired) {
                    // The review account needs no code: claim at once.
                    machine.register(name, sent.number, server.trim(), null)
                    onDone()
                    return@launch
                }
                clock = ResendClock(System.currentTimeMillis())
                code = ""
                sentTo = sent.number
            } catch (e: ClaimFailure) {
                error = e.message
            } finally {
                busy = false
            }
        }
    }

    fun claim(to: String) {
        busy = true
        error = null
        scope.launch {
            try {
                machine.register(name, to, server.trim(), code)
                onDone()
            } catch (e: ClaimFailure) {
                error = e.message
            } finally {
                busy = false
            }
        }
    }

    fun save() {
        busy = true
        error = null
        scope.launch {
            try {
                machine.rename(name)
                onDone()
            } catch (e: RenameFailure) {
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
        } else if (!needsSetup) {
            onDone()
        }
    }
    if (sentTo != null || !needsSetup) BackHandler(onBack = ::back)

    val to = sentTo
    val rename = to == null && machine.isRename(number, server.trim())
    // Step 1 sends the code with VERIFY, beside the FAX NO. field; the bar
    // only saves a new name or claims.
    val trailing: Pair<String, () -> Unit>? = when {
        to != null -> if (busy) "SAVING" to {} else "CLAIM" to { claim(to) }
        rename -> if (busy) "SAVING" to {} else "SAVE" to ::save
        else -> null
    }
    val verifyEnabled = !busy && !rename && name.isNotBlank() && number.isNotBlank()
    val trailingEnabled = !busy && when {
        to != null -> CodeEntry.isComplete(code)
        else -> name.isNotBlank() && number.isNotBlank()
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().imePadding()) {
        SheetBar(
            title = "FAX NUMBER",
            leading = if (needsSetup) null else "CANCEL" to onDone,
            trailing = trailing,
            trailingEnabled = trailingEnabled,
        )
        Column(Modifier.verticalScroll(rememberScrollState())) {
          Column(Modifier.padding(horizontal = 16.dp)) {
            if (to == null) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text("NAME") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.Characters,
                        autoCorrectEnabled = false,
                        imeAction = if (rename) ImeAction.Done else ImeAction.Next,
                    ),
                    keyboardActions = KeyboardActions(onDone = { if (rename && trailingEnabled) save() }),
                    modifier = Modifier.fillMaxWidth().padding(top = 16.dp).testTag("setup-name"),
                )
                // Set up already: the addresses are NUMBERS, below.
                if (config?.isRegistered != true) {
                    Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        OutlinedTextField(
                            value = number,
                            onValueChange = { number = it },
                            label = { Text("FAX NO.") },
                            singleLine = true,
                            keyboardOptions = FaxNumberKeyboard,
                            modifier = Modifier.weight(1f).testTag("setup-number"),
                        )
                        // The number already claimed needs no code: SAVE renames.
                        TextButton(
                            onClick = ::sendCode,
                            enabled = verifyEnabled,
                            modifier = Modifier.padding(start = 8.dp, top = 8.dp).testTag("setup-verify"),
                        ) { Text(if (busy && !rename) "SENDING" else "VERIFY") }
                    }
                    Text(
                        // Numbers are off on the server (ENABLE_PHONE) until the SMS number is approved.
                        "EMAIL FOR NOW. PHONE SUPPORT COMING SOON",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.secondary,
                        modifier = Modifier.padding(top = 6.dp),
                    )
                }
            } else {
                OutlinedTextField(
                    value = code,
                    onValueChange = { code = CodeEntry.clean(it) },
                    label = { Text("CODE") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword, autoCorrectEnabled = false),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(top = 16.dp)
                        .focusRequester(codeFocus)
                        // Offers the code from the text message where the keyboard can (no SMS permission).
                        .semantics { contentType = ContentType.SmsOtpCode }
                        .testTag("setup-code"),
                )
                Text(
                    CodeEntry.sentNote(to),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.secondary,
                    modifier = Modifier.padding(top = 6.dp),
                )
                TextButton(
                    onClick = ::sendCode,
                    enabled = !busy && clock.canResend(now),
                    modifier = Modifier.padding(top = 12.dp).testTag("setup-send-again"),
                ) { Text(clock.label(now)) }
                TextButton(onClick = ::back, enabled = !busy) { Text("CHANGE FAX NO.") }
                LaunchedEffect(to) { runCatching { codeFocus.requestFocus() } }
            }
            error?.let { Text(it, modifier = Modifier.padding(vertical = 16.dp).testTag("setup-error")) }
          }
            // The account's addresses, the default marked. NumberSheets.kt.
            val c = config
            if (to == null && c != null && c.isRegistered) {
                NumbersSection(c, enabled = !busy, onOpen = onNumber, onAdd = onAddNumber)
            }
            // The machines a fax comes out on: ON SCREEN, then the printers. MachineSheets.kt.
            if (to == null) MachinesSection(enabled = !busy, onOpen = onMachine, onAdd = onAddMachine, onServer = onServerPrinter)
            // The e-reader needs the machine's token, so only once it is claimed.
            if (to == null && !needsSetup) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clickable(enabled = !busy, onClick = onReader)
                        .padding(horizontal = 16.dp, vertical = 20.dp)
                        .testTag("setup-reader"),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text("E-READER", color = MaterialTheme.colorScheme.secondary)
                    Text(if (reader) "CROSSPOINT" else "NONE")
                }
            }
            // NOTIFICATIONS: the INCOMING FAX notification (Push.kt).
            // RECEIPTS: tell senders VIEWED and PRINTED (docs/plans/2026-12-20-viewed-printed.md, decision 9).
            if (to == null && !needsSetup) {
                val notifications by FaxNotifications.on.collectAsState()
                val blocked by FaxNotifications.blocked.collectAsState()
                SwitchRow(
                    "NOTIFICATIONS",
                    if (blocked) "NOTIFICATIONS ARE BLOCKED FOR FACSIMILE. TURN THIS ON TO OPEN SETTINGS." else "SHOW AN ALERT WHEN A FAX ARRIVES. OFF, FAXES STILL PRINT.",
                    notifications, !busy, "setup-notifications", onNotifications,
                )
                val receipts by machine.receiptsOn.collectAsState()
                SwitchRow("RECEIPTS", "TELL SENDERS WHEN A FAX IS VIEWED OR PRINTED", receipts, !busy, "setup-receipts", machine::setReceipts)
            }
            // The build number is the commit count; the commit follows it.
            Row(
                Modifier.fillMaxWidth().padding(vertical = 20.dp).testTag("setup-version"),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text("VERSION", color = MaterialTheme.colorScheme.secondary)
                Text(BuildLine.of(BuildConfig.VERSION_NAME, BuildConfig.VERSION_CODE, BuildConfig.COMMIT))
            }
        }
    }
}

/** A labeled switch with a line under it. */
@Composable
private fun SwitchRow(label: String, note: String, on: Boolean, enabled: Boolean, tag: String, onChange: (Boolean) -> Unit) {
    Column(
        Modifier
            .fillMaxWidth()
            .toggleable(value = on, enabled = enabled, role = Role.Switch, onValueChange = onChange)
            .padding(horizontal = 16.dp, vertical = 12.dp)
            .testTag(tag),
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(label, color = MaterialTheme.colorScheme.secondary, modifier = Modifier.weight(1f))
            Switch(
                checked = on,
                onCheckedChange = null,
                colors = SwitchDefaults.colors(
                    checkedTrackColor = Palette.ink,
                    checkedThumbColor = Palette.paper,
                    checkedBorderColor = Palette.ink,
                ),
            )
        }
        Text(
            note,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.secondary,
            modifier = Modifier.padding(top = 4.dp),
        )
    }
}

/**
 * Setup's VERSION row: versionName, the build number and the commit the
 * build was made from, as "0.1 (22) · 0AEFDFC", the same line as iOS's
 * BuildInfo. versionName and versionCode come from android/app/build.gradle.kts.
 */
object BuildLine {
    fun of(version: String, build: Int, commit: String): String {
        val short = commit.take(7).uppercase()
        return if (short.isEmpty()) "$version ($build)" else "$version ($build) · $short"
    }
}

/**
 * The FAX NO. field's keyboard: no capitals, no corrections. Its ?123 page
 * has the digits and +, and the letters page an @, for the address a machine
 * may also be (never named in the app).
 */
val FaxNumberKeyboard = KeyboardOptions(
    keyboardType = KeyboardType.Ascii,
    capitalization = KeyboardCapitalization.None,
    autoCorrectEnabled = false,
)

/**
 * The widget's picture at three sizes, as the launcher would ask for them,
 * drawn by the same [WidgetPicture] code and shown one bitmap pixel per
 * device pixel. A debug screen: `-e show widgets`. With `short`
 * (`-e show widgets_short`) only the top 160 rows of the latest fax, a sheet
 * that fits.
 */
@Composable
fun WidgetPreviews(machine: Machine, short: Boolean = false, onDone: () -> Unit) {
    BackHandler(onBack = onDone)
    val density = LocalDensity.current
    val fax = remember { machine.store.latest() }
    val source = remember(fax, short) {
        fax?.let { machine.image(it) }?.let { if (short) Bitmap.createBitmap(it, 0, 0, it.width, minOf(it.height, 160)) else it }
    }
    // Widths in dp of a 2x2, 3x2 and 4x2 widget on a phone; the same height.
    val sizes = listOf("SMALL" to 150, "MEDIUM" to 230, "LARGE" to 340)
    Column(Modifier.fillMaxSize().background(Palette.ground).statusBarsPadding().navigationBarsPadding()) {
        SheetBar(title = "WIDGETS", leading = "DONE" to onDone, trailing = null)
        Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            for ((label, widthDp) in sizes) {
                val boxW = with(density) { widthDp.dp.roundToPx() }
                val boxH = with(density) { 170.dp.roundToPx() }
                val picture = remember(source, boxW, boxH) { WidgetPicture.draw(source, boxW, boxH, density.density) }
                val fit = WidgetPicture.fit(source, boxW, boxH, density.density)
                Text(
                    "$label ${widthDp}x170 DP, ${boxW}x$boxH PX, " +
                        (fit.pixelsPerDot?.let { "$it PX PER DOT" } ?: "SCALED DOWN, SMOOTHED") + if (fit.fits) ", WHOLE SHEET" else ", RUNS OFF",
                    style = MaterialTheme.typography.labelSmall,
                )
                Box(
                    Modifier
                        .size(with(density) { boxW.toDp() }, with(density) { boxH.toDp() })
                        .clip(RoundedCornerShape(16.dp))
                        // A stand-in for the wallpaper: the widget has no background.
                        .background(Brush.linearGradient(listOf(Color(0xFFE08A3C), Color(0xFF7A4FB5), Color(0xFF2F6FD0)))),
                    contentAlignment = androidx.compose.ui.Alignment.TopStart,
                ) {
                    val bitmap = remember(picture) { picture.asImageBitmap() }
                    Image(
                        bitmap,
                        contentDescription = fax?.ref?.let { "FAX $it" } ?: "NO FAX",
                        filterQuality = FilterQuality.None,
                        modifier = Modifier.size(with(density) { picture.width.toDp() }, with(density) { picture.height.toDp() }),
                    )
                }
            }
        }
    }
}
