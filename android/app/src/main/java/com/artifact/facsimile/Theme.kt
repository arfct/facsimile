package com.artifact.facsimile

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.Typography
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Colours shared by the roll and the widget. The paper is white. */
object Palette {
    val paper = Color.White
    val ground = Color(0xFFDBDBDB)
    val groundDark = Color(0xFF292929)
    val housing = Color(0xFF121212)
    val ink = Color.Black

    /** The widget's ordinary background (res/drawable/widget_background.xml). */
    val widgetGround = Color(0xFFE6E6E3)
}

private val mono = FontFamily.Monospace

private val typography = Typography().let { t ->
    fun TextStyle.m() = copy(fontFamily = mono)
    Typography(
        titleMedium = t.titleMedium.m().copy(fontWeight = FontWeight.SemiBold, letterSpacing = 1.sp),
        bodyLarge = t.bodyLarge.m(),
        bodyMedium = t.bodyMedium.m(),
        bodySmall = t.bodySmall.m(),
        labelLarge = t.labelLarge.m().copy(letterSpacing = 1.sp),
        labelMedium = t.labelMedium.m(),
        labelSmall = t.labelSmall.m(),
    )
}

@Composable
fun FacsimileTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = lightColorScheme(
            primary = Color.Black,
            onPrimary = Color.White,
            surface = Color(0xFFF4F4F2),
            background = Color(0xFFF4F4F2),
            secondary = Color(0xFF555555),
        ),
        typography = typography,
        content = content,
    )
}

/** A sheet's bar: a button on each side and the title in the middle, as on iOS. */
@Composable
fun SheetBar(
    title: String,
    leading: Pair<String, () -> Unit>?,
    trailing: Pair<String, () -> Unit>?,
    trailingEnabled: Boolean = true,
) {
    Box(Modifier.fillMaxWidth().height(56.dp).padding(horizontal = 8.dp)) {
        Text(title, style = MaterialTheme.typography.titleMedium, modifier = Modifier.align(Alignment.Center))
        Row(Modifier.fillMaxWidth().align(Alignment.Center), horizontalArrangement = Arrangement.SpaceBetween) {
            if (leading != null) TextButton(onClick = leading.second) { Text(leading.first) } else Box(Modifier)
            if (trailing != null) {
                TextButton(onClick = trailing.second, enabled = trailingEnabled) { Text(trailing.first) }
            }
        }
    }
    HorizontalDivider()
}

@Composable
fun SectionLabel(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        style = MaterialTheme.typography.labelMedium,
        color = MaterialTheme.colorScheme.secondary,
        modifier = modifier.padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 6.dp),
    )
}
