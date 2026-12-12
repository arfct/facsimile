package com.artifact.facsimile

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.unit.DpSize
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalContext
import androidx.glance.LocalSize
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.SizeMode
import androidx.glance.action.actionStartActivity
import androidx.glance.appwidget.provideContent
import androidx.glance.appwidget.updateAll
import androidx.glance.action.clickable
import androidx.glance.background
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.ContentScale
import androidx.glance.layout.fillMaxSize
import androidx.glance.semantics.contentDescription
import androidx.glance.semantics.semantics
import kotlin.math.roundToInt

/**
 * The latest fax, from the PNG the app rendered and saved. The WebView runs
 * in the app, never here: this only draws a picture, the same one 384-dot
 * picture at every size (see [WidgetFit] and [WidgetPicture]).
 */
class FaxWidget : GlanceAppWidget() {
    override val sizeMode: SizeMode = SizeMode.Exact

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val station = Station.get(context)
        provideContent {
            // Follow the saved faxes, so an update reaches a session that is already running.
            val faxes by station.faxes.collectAsState()
            val fax = remember(faxes) { station.store.latest() }
            val source = remember(fax?.id) { fax?.let { station.image(it) } }
            logInfo(Tag.WIDGET, if (fax == null) "No fax saved; blank paper" else "Showing ${fax.id}, image ${if (source == null) "missing" else "loaded"}")
            Content(source, fax?.ref)
        }
    }

    @Composable
    private fun Content(source: Bitmap?, ref: String?) {
        val context = LocalContext.current
        val size: DpSize = LocalSize.current
        val density = context.resources.displayMetrics.density
        val boxW = (size.width.value * density).roundToInt().coerceAtLeast(1)
        val boxH = (size.height.value * density).roundToInt().coerceAtLeast(1)
        val picture = WidgetPicture.draw(source, boxW, boxH, density)
        Box(
            modifier = GlanceModifier
                .fillMaxSize()
                .background(ImageProvider(R.drawable.widget_background))
                .clickable(actionStartActivity<MainActivity>())
                .semantics { contentDescription = ref?.let { "FAX $it" } ?: "NO FAX" },
            contentAlignment = Alignment.TopStart,
        ) {
            Image(
                provider = ImageProvider(picture),
                contentDescription = null,
                contentScale = ContentScale.FillBounds,
                modifier = GlanceModifier.fillMaxSize(),
            )
        }
    }

    companion object {
        suspend fun refresh(context: Context) {
            runCatching { FaxWidget().updateAll(context) }
                .onFailure { logError(Tag.WIDGET, "Widget update failed: ${it.message}") }
        }
    }
}

class FaxWidgetReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget: GlanceAppWidget = FaxWidget()
}

/**
 * Draws what the widget shows, as one bitmap the size of the widget: the
 * print as one torn piece of paper set in 14 dp from the edges with a drop
 * shadow, teeth on top, and teeth at the bottom only when the whole sheet
 * fits (else it runs off the bottom). Only the visible rows of the source are
 * drawn, so the bitmap is no bigger than the widget, well under RemoteViews'
 * bitmap memory limit. The background behind it is transparent; the widget's
 * own background shows.
 */
object WidgetPicture {
    const val INSET_DP = 14f
    const val HEAD_DP = 8f

    fun fit(source: Bitmap?, boxW: Int, boxH: Int, density: Float, dots: Int = 384): WidgetFit =
        WidgetFit.of(
            boxW, boxH, source?.width ?: dots, source?.height, dots,
            inset = (INSET_DP * density).roundToInt(),
            head = (HEAD_DP * density).roundToInt(),
        )

    fun draw(source: Bitmap?, boxW: Int, boxH: Int, density: Float, dots: Int = 384): Bitmap {
        val fit = fit(source, boxW, boxH, density, dots)
        val out = Bitmap.createBitmap(boxW, boxH, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        if (fit.pieceWidth <= 0 || fit.pieceHeight <= 0) return out
        val path = TornPaper.androidPath(fit.pieceWidth.toFloat(), fit.pieceHeight.toFloat(), top = true, bottom = fit.fits, density = density)
        canvas.save()
        canvas.translate(fit.pieceX.toFloat(), fit.pieceY.toFloat())
        val paper = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            setShadowLayer(5f * density, 0f, 2f * density, Color.argb(90, 0, 0, 0))
        }
        canvas.drawPath(path, paper)
        if (source != null && fit.sourceRows > 0) {
            canvas.clipPath(path)
            val paint = Paint().apply {
                isFilterBitmap = fit.smooth
                isAntiAlias = fit.smooth
            }
            val head = (HEAD_DP * density).roundToInt()
            val rowsPx = (fit.sourceRows.toDouble() * fit.pieceWidth / source.width).roundToInt()
            canvas.drawBitmap(source, Rect(0, 0, source.width, fit.sourceRows), Rect(0, head, fit.pieceWidth, head + rowsPx), paint)
        }
        canvas.restore()
        return out
    }
}
