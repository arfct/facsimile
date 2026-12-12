package com.artifact.facsimile

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

/** One sheet: the station's name and number, and in debug builds the server. Claiming a number is the whole account. */
@Composable
fun SetupSheet(station: Station, onDone: () -> Unit) {
    val config by station.config.collectAsState()
    val scope = rememberCoroutineScope()
    var name by remember(config) { mutableStateOf(config?.name.orEmpty()) }
    var number by remember(config) { mutableStateOf(config?.number?.let(PhoneNumber::display).orEmpty()) }
    var server by remember(config) { mutableStateOf(config?.server ?: Servers.default) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val needsSetup = config?.isRegistered != true
    if (!needsSetup) BackHandler(onBack = onDone)

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().imePadding()) {
        SheetBar(
            title = "STATION",
            leading = if (needsSetup) null else "CANCEL" to onDone,
            trailing = (if (busy) "SAVING" else "SAVE") to {
                busy = true
                error = null
                scope.launch {
                    try {
                        station.register(name, number, server.trim())
                        onDone()
                    } catch (e: Station.RegisterFailure) {
                        error = e.message
                    } finally {
                        busy = false
                    }
                }
            },
            trailingEnabled = !busy && name.isNotBlank() && number.isNotBlank(),
        )
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
            OutlinedTextField(
                value = name,
                onValueChange = { name = it },
                label = { Text("NAME") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false),
                modifier = Modifier.fillMaxWidth().padding(top = 16.dp),
            )
            OutlinedTextField(
                value = number,
                onValueChange = { number = it },
                label = { Text("FAX NO.") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone),
                modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
            )
            Text(
                "YOUR PHONE NUMBER IS THIS STATION'S FAX NO.",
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
            error?.let { Text(it, modifier = Modifier.padding(vertical = 16.dp)) }
            val c = config
            if (c != null && c.isRegistered) {
                Row(Modifier.fillMaxWidth().padding(vertical = 20.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text("STATION", color = MaterialTheme.colorScheme.secondary)
                    Text(PhoneNumber.display(c.number))
                }
            }
        }
    }
}

/**
 * The widget's picture at three sizes, as the launcher would ask for them,
 * drawn by the same [WidgetPicture] code and shown one bitmap pixel per
 * device pixel. A debug screen: `-e show widgets`.
 */
@Composable
fun WidgetPreviews(station: Station, onDone: () -> Unit) {
    BackHandler(onBack = onDone)
    val density = LocalDensity.current
    val fax = remember { station.store.latest() }
    val source = remember(fax) { fax?.let { station.image(it) } }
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
