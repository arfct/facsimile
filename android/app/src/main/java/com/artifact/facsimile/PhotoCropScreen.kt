package com.artifact.facsimile

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import java.util.Locale
import kotlin.math.roundToInt

/**
 * The CROP screen (docs/plans/2026-12-19-photo-crop.md): the photo in colour
 * under a frame of the ratio, the outside dimmed. Pinch zooms (1 to 3) and a
 * drag moves the photo under the frame, never past its edges. The ratios are
 * in a row under the photo. RESET returns to ORIGINAL at zoom 1; DONE keeps
 * the crop through [onDone]; back leaves the crop as it was.
 */
@Composable
fun PhotoCropScreen(source: Bitmap, start: PhotoCrop, index: Int, onDone: (PhotoCrop) -> Unit, onCancel: () -> Unit) {
    val sw = source.width
    val sh = source.height
    var crop by remember(source) { mutableStateOf(start) }
    val image = remember(source) { source.asImageBitmap() }
    Dialog(onDismissRequest = onCancel, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        SystemBars(lightTop = true)
        BackHandler(onBack = onCancel)
        Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding()) {
            SheetBar(
                title = "CROP PHOTO ${index + 1}",
                leading = "RESET" to { crop = PhotoCrop.WHOLE },
                trailing = "DONE" to { onDone(crop) },
            )
            val zoom = crop.zoom(sw, sh)
            BoxWithConstraints(
                Modifier.fillMaxWidth().weight(1f).clipToBounds().background(Palette.housing)
                    .semantics { contentDescription = "PHOTO ${index + 1}, ${crop.ratio.label}, ZOOM ${zoomLabel(zoom)}" },
            ) {
                val density = LocalDensity.current
                val areaW = with(density) { maxWidth.toPx() }
                val areaH = with(density) { maxHeight.toPx() }
                val margin = with(density) { 24.dp.toPx() }
                // The frame: the ratio's shape, as large as the area allows.
                val a = crop.ratio.aspect(sw, sh).toFloat()
                val frameW = minOf(areaW - 2 * margin, (areaH - 2 * margin) * a).coerceAtLeast(1f)
                val frameH = frameW / a
                val frameLeft = (areaW - frameW) / 2
                val frameTop = (areaH - frameH) / 2
                Canvas(
                    Modifier.fillMaxSize().pointerInput(sw, sh, frameW) {
                        detectTransformGestures { _, pan, zoomChange, _ ->
                            var next = crop
                            if (zoomChange != 1f) next = next.zoomed(next.zoom(sw, sh) * zoomChange, sw, sh)
                            // Screen pixels per photo pixel, at the crop being made.
                            val s = frameW / (next.w * sw)
                            next = next.moved(-pan.x / s / sw, -pan.y / s / sh)
                            crop = next
                        }
                    },
                ) {
                    val s = frameW / (crop.w * sw).toFloat()
                    val left = frameLeft - (crop.x * sw).toFloat() * s
                    val top = frameTop - (crop.y * sh).toFloat() * s
                    drawImage(
                        image,
                        srcOffset = IntOffset.Zero,
                        srcSize = IntSize(sw, sh),
                        dstOffset = IntOffset(left.roundToInt(), top.roundToInt()),
                        dstSize = IntSize((sw * s).roundToInt(), (sh * s).roundToInt()),
                        filterQuality = FilterQuality.Medium,
                    )
                    // The outside of the frame dimmed: above, below, then either side.
                    val dim = Color.Black.copy(alpha = 0.6f)
                    drawRect(dim, Offset.Zero, Size(size.width, frameTop))
                    drawRect(dim, Offset(0f, frameTop + frameH), Size(size.width, size.height - frameTop - frameH))
                    drawRect(dim, Offset(0f, frameTop), Size(frameLeft, frameH))
                    drawRect(dim, Offset(frameLeft + frameW, frameTop), Size(size.width - frameLeft - frameW, frameH))
                    drawRect(Color.White, Offset(frameLeft, frameTop), Size(frameW, frameH), style = Stroke(width = 1.dp.toPx()))
                }
            }
            HorizontalDivider()
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 8.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                for (r in PhotoCrop.Ratio.entries) {
                    val on = r == crop.ratio
                    Text(
                        r.label,
                        fontWeight = FontWeight.SemiBold,
                        color = if (on) Palette.paper else MaterialTheme.colorScheme.onBackground,
                        modifier = Modifier
                            .heightIn(min = 40.dp)
                            .background(if (on) Palette.ink else Color.Transparent)
                            .selectable(selected = on, role = Role.RadioButton) { crop = crop.withRatio(r, sw, sh) }
                            .padding(horizontal = 8.dp, vertical = 10.dp),
                    )
                }
            }
            Text(
                "ZOOM ${zoomLabel(zoom)}. PINCH TO ZOOM, DRAG TO MOVE.",
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.secondary,
                modifier = Modifier.padding(horizontal = 16.dp).padding(bottom = 12.dp),
            )
        }
    }
}

private fun zoomLabel(zoom: Double): String = String.format(Locale.US, "%.1f×", zoom)
