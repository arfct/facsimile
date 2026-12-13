package com.artifact.facsimile

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * One sheet, two steps. First the machine's name and FAX NO. (and in debug
 * builds the server) and SEND CODE; then the code texted to the number and
 * CLAIM. Claiming a number is the whole account. As SetupView on iOS.
 */
@Composable
fun SetupSheet(machine: Machine, onPrinter: () -> Unit, onReader: () -> Unit, onDone: () -> Unit) {
    val config by machine.config.collectAsState()
    val scope = rememberCoroutineScope()
    var name by remember(config) { mutableStateOf(config?.name.orEmpty()) }
    var number by remember(config) { mutableStateOf(config?.number?.let(PhoneNumber::display).orEmpty()) }
    var server by remember(config) { mutableStateOf(config?.server ?: Servers.default) }
    // Null on step 1; on step 2 the number (E.164) or address the code was sent to.
    var sentTo by remember { mutableStateOf<String?>(null) }
    var code by remember { mutableStateOf("") }
    var clock by remember { mutableStateOf(ResendClock()) }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val needsSetup = config?.isRegistered != true
    val printer by Printer.get(androidx.compose.ui.platform.LocalContext.current).saved.collectAsState()
    val reader by Reader.get(androidx.compose.ui.platform.LocalContext.current).isSetUp.collectAsState()
    val codeFocus = remember { FocusRequester() }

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
    val trailing: Pair<String, () -> Unit> = when {
        busy -> (if (to == null && !rename) "SENDING" else "SAVING") to {}
        to != null -> "CLAIM" to { claim(to) }
        rename -> "SAVE" to {
            machine.rename(name)
            onDone()
        }
        else -> "SEND CODE" to ::sendCode
    }
    val trailingEnabled = !busy && when {
        to != null -> CodeEntry.isComplete(code)
        else -> name.isNotBlank() && number.isNotBlank()
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().imePadding()) {
        SheetBar(
            title = "MACHINE",
            leading = if (needsSetup) null else "CANCEL" to onDone,
            trailing = trailing,
            trailingEnabled = trailingEnabled,
        )
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
            if (to == null) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text("NAME") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false),
                    modifier = Modifier.fillMaxWidth().padding(top = 16.dp).testTag("setup-name"),
                )
                OutlinedTextField(
                    value = number,
                    onValueChange = { number = it },
                    label = { Text("FAX NO.") },
                    singleLine = true,
                    keyboardOptions = FaxNumberKeyboard,
                    modifier = Modifier.fillMaxWidth().padding(top = 8.dp).testTag("setup-number"),
                )
                Text(
                    // Numbers are off on the server (ENABLE_PHONE) until the SMS number is approved.
                    "FOR NOW, WRITE AN EMAIL ADDRESS AS THE FAX NO. A CODE GOES TO IT BY EMAIL. TEXT MESSAGES TO PHONES COME LATER.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.secondary,
                    modifier = Modifier.padding(top = 6.dp),
                )
                if (BuildConfig.DEBUG) {
                    OutlinedTextField(
                        value = server,
                        onValueChange = { server = it },
                        label = { Text("SERVER") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
                        modifier = Modifier.fillMaxWidth().padding(top = 16.dp),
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
            val c = config
            if (c != null && c.isRegistered) {
                Row(Modifier.fillMaxWidth().padding(vertical = 20.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text("MACHINE", color = MaterialTheme.colorScheme.secondary)
                    Text(PhoneNumber.display(c.number))
                }
            }
            if (to == null) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clickable(enabled = !busy, onClick = onPrinter)
                        .padding(vertical = 20.dp)
                        .testTag("setup-printer"),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text("PRINTER", color = MaterialTheme.colorScheme.secondary)
                    Text(printer?.name?.uppercase() ?: "NONE")
                }
            }
            // The e-reader needs the machine's token, so only once it is claimed.
            if (to == null && !needsSetup) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clickable(enabled = !busy, onClick = onReader)
                        .padding(vertical = 20.dp)
                        .testTag("setup-reader"),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text("E-READER", color = MaterialTheme.colorScheme.secondary)
                    Text(if (reader) "CROSSPOINT" else "NONE")
                }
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
