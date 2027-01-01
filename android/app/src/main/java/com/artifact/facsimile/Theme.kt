package com.artifact.facsimile

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.Typography
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat

/** Colours shared by the roll and the widget. The paper is white. */
object Palette {
    val paper = Color.White
    val ground = Color(0xFFDBDBDB)
    val groundDark = Color(0xFF292929)
    val housing = Color(0xFF121212)
    val ink = Color.Black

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
            // Neutral greys where Material's defaults are tinted purple:
            // menus, sheets, dialogs, fields and selected segments.
            onSurface = Color(0xFF1A1A1A),
            onBackground = Color(0xFF1A1A1A),
            surfaceTint = Color(0xFF555555),
            surfaceVariant = Color(0xFFE5E5E4),
            onSurfaceVariant = Color(0xFF555555),
            surfaceContainerLowest = Color.White,
            surfaceContainerLow = Color(0xFFF7F7F6),
            surfaceContainer = Color.White,
            surfaceContainerHigh = Color(0xFFEBEBEA),
            surfaceContainerHighest = Color(0xFFE5E5E4),
            primaryContainer = Color(0xFFE5E5E4),
            onPrimaryContainer = Color.Black,
            secondaryContainer = Color(0xFFE5E5E4),
            onSecondaryContainer = Color(0xFF1A1A1A),
            tertiary = Color(0xFF555555),
            onTertiary = Color.White,
            tertiaryContainer = Color(0xFFE5E5E4),
            onTertiaryContainer = Color(0xFF1A1A1A),
            outline = Color(0xFF8A8A8A),
            outlineVariant = Color(0xFFD0D0D0),
        ),
        typography = typography,
        content = content,
    )
}

/**
 * Sets the clock and icons of the system's bars to show on what is under them: dark ones on a
 * light ground, light ones on a dark. By what is drawn, not by the phone's dark theme, which
 * only the roll follows. In a dialog it sets the dialog's own window.
 */
@Composable
fun SystemBars(lightTop: Boolean, lightBottom: Boolean = lightTop) {
    val view = LocalView.current
    SideEffect {
        val window = (view.parent as? DialogWindowProvider)?.window ?: view.context.findActivity()?.window ?: return@SideEffect
        // The app draws to the edge under both bars, so the system adds no band of its own.
        window.isNavigationBarContrastEnforced = false
        WindowCompat.getInsetsController(window, view).apply {
            isAppearanceLightStatusBars = lightTop
            isAppearanceLightNavigationBars = lightBottom
        }
    }
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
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

/**
 * An item of a long-press menu: its icon, then its label, both in neutral ink;
 * `destructive` puts both in the error colour, as iOS draws DELETE.
 */
@Composable
fun MenuItem(
    label: String,
    @DrawableRes icon: Int?,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    destructive: Boolean = false,
    /** A second, quieter line: the printer PRINT goes to. */
    subtitle: String? = null,
) {
    val tint = if (destructive) MaterialTheme.colorScheme.error else Color(0xFF1A1A1A)
    DropdownMenuItem(
        text = {
            Column {
                Text(label, color = tint)
                if (subtitle != null) Text(subtitle, color = Color(0xFF737373), style = MaterialTheme.typography.bodySmall)
            }
        },
        leadingIcon = icon?.let { { Icon(painterResource(it), contentDescription = null, tint = tint, modifier = Modifier.size(20.dp)) } },
        onClick = onClick,
        modifier = modifier,
    )
}
