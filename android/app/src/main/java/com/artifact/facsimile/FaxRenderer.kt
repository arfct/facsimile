package com.artifact.facsimile

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.util.DisplayMetrics
import android.view.View
import android.view.ViewGroup
import android.webkit.ConsoleMessage
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.webkit.WebViewAssetLoader
import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import java.lang.ref.WeakReference
import kotlin.math.roundToInt

/**
 * Draws a transmission with the renderer page bundled from `server/public/`
 * (plan, "The renderer") in an off-screen WebView, and returns the sheet as a
 * thresholded 1-bit bitmap, one pixel per CSS pixel. The page is served from
 * the APK's assets by [WebViewAssetLoader] on its https origin, so its
 * relative font and stylesheet URLs load as they do from the Worker.
 *
 * While the app is open the WebView sits in the activity's window under
 * everything else; with no window (the periodic worker) it is laid out by
 * hand and drawn into a software canvas.
 */
object FaxRenderer {
    class Failure(message: String) : Exception(message)

    /** [probe] is the JSON the render's probe expression gave, when one was asked for. */
    class Result(val bitmap: Threshold.Bitmap, val png: ByteArray, val captureWidth: Int, val captureHeight: Int, val probe: String? = null)

    private const val ORIGIN = "https://appassets.androidplatform.net"
    const val PAGE = "$ORIGIN/assets/public/render/index.html"

    /**
     * The page of the active package: a downloaded one under `/pkg/`, served
     * from `files/renderer/` on the same origin, or the bundled one. Read for
     * each render, so a render after an activation loads the new package.
     */
    fun page(): String = RendererPackage.activeVersion?.let { "$ORIGIN/pkg/$it/render/index.html" } ?: PAGE

    private val mutex = Mutex()
    private var hostRef: WeakReference<ViewGroup>? = null

    /** The activity's content frame, to keep the WebView in a window. */
    fun attachHost(host: ViewGroup?) {
        hostRef = host?.let { WeakReference(it) }
    }

    /**
     * [probe] is a JavaScript expression run in the page once the sheet is
     * laid out and before it is captured; its JSON value comes back in
     * [Result.probe]. The FAX sheet measures a form's fields with it
     * ([SheetFields.PROBE]).
     */
    suspend fun render(
        context: Context,
        transmission: JSONObject,
        photos: List<String>,
        dots: Int = 384,
        timeoutMs: Long = 30_000,
        probe: String? = null,
    ): Result = mutex.withLock {
        withContext(Dispatchers.Main) {
            val started = System.currentTimeMillis()
            val page = Page(context.applicationContext, dots)
            try {
                withTimeout(timeoutMs) {
                    page.load()
                    val options = JSONObject().put("dots", dots).put("photos", org.json.JSONArray(photos))
                    val size = page.call(
                        "window.facsimile.render(${transmission}, ${options})",
                    )
                    val width = size.optInt("width", dots)
                    val height = size.optInt("height", 0)
                    if (width <= 0 || height <= 0) throw Failure("render() returned no usable size")
                    if (width != dots) logError(Tag.RENDER, "render() returned width $width, asked for $dots")
                    val probed = probe?.let { page.callRaw(it) }
                    val capture = page.capture(height)
                    val argb = IntArray(capture.width * capture.height)
                    capture.getPixels(argb, 0, capture.width, 0, 0, capture.width, capture.height)
                    val cw = capture.width
                    val ch = capture.height
                    capture.recycle()
                    val small = withContext(Dispatchers.Default) { Downscale.area(argb, cw, ch, width, height) }
                    val bitmap = Threshold.bitmap(small, width, height)
                    val png = withContext(Dispatchers.Default) { Threshold.png(bitmap) }
                    val ms = System.currentTimeMillis() - started
                    logInfo(Tag.RENDER, "Rendered ${width}x$height from a ${cw}x$ch capture in $ms ms")
                    Result(bitmap, png, cw, ch, probed)
                }
            } finally {
                page.dispose()
            }
        }
    }

    /** Runs [expression] (a promise) in the loaded page and returns its JSON value as text. */
    suspend fun evaluate(context: Context, expression: String): String = mutex.withLock {
        withContext(Dispatchers.Main) {
            val page = Page(context.applicationContext, 384)
            try {
                withTimeout(20_000) {
                    page.load()
                    page.callRaw(expression)
                }
            } finally {
                page.dispose()
            }
        }
    }

    /**
     * Capture pixels per dot, whatever the phone's own density. The page sets its type on whole
     * capture pixels, so at a fractional density (2.5, 2.625) letters drift off the dots, and a
     * stroke one dot wide covers less than half of each dot it straddles and is lost at the threshold.
     */
    private const val SCALE = 3
    private var display: VirtualDisplay? = null

    /**
     * A context on a private display of [SCALE] pixels per dot. A WebView takes its density from
     * its display, not from its context's configuration, so this is what fixes it. The display
     * shows nothing, and is made once and kept.
     */
    private fun scaled(context: Context): Context {
        val d = display ?: context.getSystemService(DisplayManager::class.java)
            .createVirtualDisplay("fax", 384 * SCALE, 800 * SCALE, DisplayMetrics.DENSITY_DEFAULT * SCALE, null, 0)
            ?.also { display = it }
            ?: throw Failure("no display to draw on")
        return context.createDisplayContext(d.display)
    }

    /**
     * Keeps every canvas in memory. Chromium moves one of more than about 128 x 128 pixels to the
     * GPU, and a WebView drawn into a bitmap ([Page.capture]) leaves those blank: the QR code, and
     * at 576 dots the chart. A context made to be read often stays off the GPU.
     */
    private val SOFTWARE_CANVAS = """
        (function () {
          const getContext = HTMLCanvasElement.prototype.getContext;
          HTMLCanvasElement.prototype.getContext = function (type, options) {
            return getContext.call(this, type, type === "2d" ? Object.assign({}, options, { willReadFrequently: true }) : options);
          };
        })();
    """.trimIndent()

    /** One WebView, used for one render. */
    @SuppressLint("SetJavaScriptEnabled")
    private class Page(val context: Context, val dots: Int) {
        val widthPx = dots * SCALE
        val webView = WebView(scaled(context))
        val loaded = CompletableDeferred<Unit>()
        var pending: CompletableDeferred<String>? = null
        val host: ViewGroup? = hostRef?.get()?.takeIf { it.isAttachedToWindow }

        init {
            RendererPackage.load(context)
            val packages = File(context.filesDir, RendererPackage.DIR).apply { mkdirs() }
            val loader = WebViewAssetLoader.Builder()
                .addPathHandler("/assets/", WebViewAssetLoader.AssetsPathHandler(context))
                .addPathHandler("/pkg/", WebViewAssetLoader.InternalStoragePathHandler(context, packages))
                .build()
            webView.settings.apply {
                javaScriptEnabled = true
                allowFileAccess = false
                allowContentAccess = false
                textZoom = 100
                loadWithOverviewMode = false
                useWideViewPort = true
                blockNetworkLoads = true
            }
            webView.setBackgroundColor(Color.WHITE)
            webView.isVerticalScrollBarEnabled = false
            webView.isHorizontalScrollBarEnabled = false
            webView.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            webView.addJavascriptInterface(Bridge(), "FacsimileAndroid")
            webView.webViewClient = object : WebViewClient() {
                override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? =
                    loader.shouldInterceptRequest(request.url)

                override fun onPageFinished(view: WebView, url: String) {
                    loaded.complete(Unit)
                }

                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: android.webkit.WebResourceError) {
                    if (request.isForMainFrame) loaded.completeExceptionally(Failure("renderer page did not load: ${error.description}"))
                }

                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean = true
            }
            webView.webChromeClient = object : WebChromeClient() {
                override fun onConsoleMessage(message: ConsoleMessage): Boolean {
                    if (message.messageLevel() == ConsoleMessage.MessageLevel.ERROR) {
                        logError(Tag.RENDER, "Page: ${message.message()}")
                    }
                    return true
                }
            }
            size(heightPx = 800 * SCALE)
        }

        fun size(heightPx: Int) {
            if (host != null) {
                if (webView.parent == null) {
                    host.addView(webView, 0, FrameLayout.LayoutParams(widthPx, heightPx))
                } else {
                    webView.layoutParams = webView.layoutParams.apply {
                        width = widthPx
                        height = heightPx
                    }
                }
            }
            webView.measure(
                View.MeasureSpec.makeMeasureSpec(widthPx, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(heightPx, View.MeasureSpec.EXACTLY),
            )
            webView.layout(0, 0, widthPx, heightPx)
        }

        suspend fun load() {
            webView.loadUrl(page())
            loaded.await()
            webView.evaluateJavascript(SOFTWARE_CANVAS, null)
        }

        suspend fun call(expression: String): JSONObject = JSONObject(callRaw(expression))

        suspend fun callRaw(expression: String): String {
            val result = CompletableDeferred<String>()
            pending = result
            val script = """
                (function () {
                  Promise.resolve().then(function () { return $expression; }).then(
                    function (r) { FacsimileAndroid.done(JSON.stringify(r === undefined ? null : r)); },
                    function (e) { FacsimileAndroid.fail(String((e && e.message) || e)); });
                })();
            """.trimIndent()
            webView.evaluateJavascript(script, null)
            return result.await()
        }

        /** Lays the view out to the sheet's height and draws it, [SCALE] capture pixels per dot. */
        suspend fun capture(heightCss: Int): Bitmap {
            val heightPx = heightCss * SCALE
            size(heightPx)
            // Let Chromium lay out and paint the new size.
            val painted = CompletableDeferred<Unit>()
            webView.postVisualStateCallback(1, object : WebView.VisualStateCallback() {
                override fun onComplete(requestId: Long) {
                    painted.complete(Unit)
                }
            })
            withTimeout(5_000) { painted.await() }
            delay(120)
            val bitmap = Bitmap.createBitmap(widthPx, heightPx, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            canvas.drawColor(Color.WHITE)
            webView.draw(canvas)
            return bitmap
        }

        fun dispose() {
            (webView.parent as? ViewGroup)?.removeView(webView)
            webView.removeJavascriptInterface("FacsimileAndroid")
            webView.stopLoading()
            webView.destroy()
        }

        inner class Bridge {
            @JavascriptInterface
            fun done(json: String) {
                pending?.complete(json)
            }

            @JavascriptInterface
            fun fail(message: String) {
                pending?.completeExceptionally(Failure("render() failed: $message"))
            }
        }
    }

    /** A `data:` URL for a photo, as the renderer takes them. */
    fun dataUrl(bytes: ByteArray, type: String?): String =
        "data:${mime(type)};base64," + android.util.Base64.encodeToString(bytes, android.util.Base64.NO_WRAP)

    /** The image type a photo came with, without its parameters; JPEG when it named none. */
    fun mime(type: String?): String = type?.substringBefore(';')?.trim()?.takeIf { it.startsWith("image/") } ?: "image/jpeg"
}

/** Area-averaging downscale of ARGB pixels (alpha composited over white). */
object Downscale {
    fun area(src: IntArray, sw: Int, sh: Int, dw: Int, dh: Int): IntArray {
        require(src.size == sw * sh && dw > 0 && dh > 0)
        if (sw == dw && sh == dh) return src.copyOf()
        val out = IntArray(dw * dh)
        val fx = sw.toDouble() / dw
        val fy = sh.toDouble() / dh
        val grey = DoubleArray(dw)
        val weight = DoubleArray(dw)
        for (y in 0 until dh) {
            grey.fill(0.0)
            weight.fill(0.0)
            val y0 = y * fy
            val y1 = (y + 1) * fy
            var sy = y0.toInt()
            while (sy < y1 && sy < sh) {
                val wy = minOf(y1, sy + 1.0) - maxOf(y0, sy.toDouble())
                if (wy > 0) {
                    val row = sy * sw
                    for (x in 0 until dw) {
                        val x0 = x * fx
                        val x1 = (x + 1) * fx
                        var sx = x0.toInt()
                        while (sx < x1 && sx < sw) {
                            val wx = minOf(x1, sx + 1.0) - maxOf(x0, sx.toDouble())
                            if (wx > 0) {
                                val w = wx * wy
                                grey[x] += Threshold.grey(src[row + sx]) * w
                                weight[x] += w
                            }
                            sx++
                        }
                    }
                }
                sy++
            }
            for (x in 0 until dw) {
                val g = if (weight[x] > 0) (grey[x] / weight[x]).roundToInt().coerceIn(0, 255) else 255
                out[y * dw + x] = (0xFF shl 24) or (g shl 16) or (g shl 8) or g
            }
        }
        return out
    }
}
