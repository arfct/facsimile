package com.artifact.facsimile

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.IOException

/** Pairing or removing the reader failed; [message] is for the sheet, in its capitals. */
class ReaderFailure(message: String) : Exception(message)

/**
 * A CrossPoint e-reader that shows this machine's newest fax as its sleep
 * screen (docs/plans/2026-12-13-crosspoint.md). The reader pairs itself with
 * the server and shows a code; the phone approves the code
 * (docs/plans/2026-12-13-reader-pairing.md), then uploads a page to the
 * server after each fax, and the reader downloads it each time it sleeps.
 * The phone never connects to the reader. One reader per machine.
 */
class Reader private constructor(private val app: Context) {
    private val prefs = app.getSharedPreferences("reader", Context.MODE_PRIVATE)

    private val _isSetUp = MutableStateFlow(prefs.getBoolean(KEY_ON, false))
    val isSetUp: StateFlow<Boolean> = _isSetUp.asStateFlow()

    private fun setUp(on: Boolean) {
        // KEY_HOST is left from installing over the reader's file-transfer server.
        prefs.edit().putBoolean(KEY_ON, on).remove(KEY_HOST).apply()
        _isSetUp.value = on
    }

    // Pairing

    /**
     * Approves the reader showing [rawCode] for this machine, which replaces
     * any earlier reader. Then sends the newest saved fax, if there is one,
     * so the next sleep shows it.
     */
    suspend fun pair(rawCode: String) {
        val config = Machine.get(app).config.value
        val id = config?.machineId
        if (config == null || id == null || !config.isRegistered) throw ReaderFailure(SET_UP_FIRST)
        val code = ReaderCode.normalize(rawCode) ?: throw ReaderFailure(BAD_CODE)
        try {
            ApiClient(config.server, config.token).pairReader(id, ReaderCode.display(code))
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiError) {
            logError(Tag.READER, "Pairing failed: ${e.status} ${e.body}")
            throw ReaderFailure(
                when (e.status) {
                    404 -> UNKNOWN_CODE
                    410 -> EXPIRED_CODE
                    else -> NO_ANSWER
                },
            )
        } catch (e: Exception) {
            logError(Tag.READER, "Pairing failed: ${e.message}")
            throw ReaderFailure(NO_ANSWER)
        }
        setUp(true)
        logInfo(Tag.READER, "Paired a reader")
        Machine.get(app).store.latest()?.let { sendSaved(it) }
    }

    /** Forgets the reader here and on the server, which deletes its page. */
    suspend fun remove() {
        val config = Machine.get(app).config.value
        val id = config?.machineId
        if (config != null && id != null) {
            try {
                ApiClient(config.server, config.token).removeReader(id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                logError(Tag.READER, "Remove failed: ${e.message}")
                throw ReaderFailure(NO_ANSWER)
            }
        }
        setUp(false)
        logInfo(Tag.READER, "Removed the reader")
    }

    /** Forgets the reader here only (debug reset: the machine is gone). */
    fun forget() = setUp(false)

    // Pages

    /**
     * After a fax is saved: renders it again at the reader's width and sends
     * the page. Never throws; a failure is logged and printing goes on.
     */
    suspend fun received(transmission: JSONObject, photos: List<String>) {
        if (!_isSetUp.value) return
        try {
            val result = FaxRenderer.render(app, transmission, photos, ReaderPage.WIDTH)
            send(withContext(Dispatchers.Default) { ReaderPage.encode(result.bitmap) })
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.READER, "Page not sent: ${e.message ?: e.javaClass.simpleName}")
        }
    }

    /**
     * A fax saved before the reader was paired, from its saved PNG (rendered
     * at the machine's width, so scaled to the reader's). Never throws.
     */
    private suspend fun sendSaved(fax: SavedFax) {
        try {
            val page = withContext(Dispatchers.Default) {
                val png = BitmapFactory.decodeFile(Machine.get(app).store.imageFile(fax).path, BitmapFactory.Options().apply { inPreferredConfig = Bitmap.Config.ARGB_8888 }) ?: throw IOException("no image for ${fax.id}")
                ReaderPage.encode(scaled(png))
            }
            send(page)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.READER, "Saved page not sent: ${e.message ?: e.javaClass.simpleName}")
        }
    }

    private suspend fun send(bmp: ByteArray) {
        val config = Machine.get(app).config.value ?: return
        val id = config.machineId ?: return
        try {
            ApiClient(config.server, config.token).putReaderScreen(id, bmp)
            logInfo(Tag.READER, "Sent a page of ${bmp.size} bytes")
        } catch (e: ApiError) {
            if (e.status == 404 && e.body == "no-reader") {
                // Removed elsewhere, or paired again on another phone: stop sending.
                setUp(false)
                logInfo(Tag.READER, "The server has no reader; forgot it")
            } else throw e
        }
    }

    /** [png] at the reader's width, only the rows the page shows, thresholded. */
    private fun scaled(png: Bitmap): Threshold.Bitmap {
        val w = ReaderPage.WIDTH
        val h = maxOf(1, minOf(ReaderPage.HEIGHT, Math.round(png.height * w.toFloat() / png.width)))
        val source = png.height.coerceAtMost(maxOf(1, Math.round(h * png.width.toFloat() / w)))
        val top = Bitmap.createBitmap(png, 0, 0, png.width, source)
        val sized = Bitmap.createScaledBitmap(top, w, h, true)
        val argb = IntArray(w * h)
        sized.getPixels(argb, 0, w, 0, 0, w, h)
        return Threshold.bitmap(argb, w, h)
    }

    companion object {
        /** Where the plugin's files are served, on the machine's server (the plan's decision 2). */
        const val PLUGIN_PATH = "/crosspoint/"
        const val SET_UP_FIRST = "FINISH SETUP FIRST: CLAIM THIS MACHINE'S FAX NUMBER, THEN PAIR THE READER."
        const val BAD_CODE = "WRITE THE 8-CHARACTER CODE ON THE READER'S SCREEN."
        const val UNKNOWN_CODE = "NO READER IS WAITING WITH THAT CODE. CHECK THE CODE ON THE READER'S SCREEN."
        const val EXPIRED_CODE = "THAT CODE EXPIRED. OPEN HOME > PLUGINS > FACSIMILE ON THE READER AGAIN FOR A NEW ONE."
        const val NO_ANSWER = "THE SERVER DID NOT ANSWER. TRY AGAIN."
        private const val KEY_ON = "on"
        private const val KEY_HOST = "host"

        @Volatile private var instance: Reader? = null

        fun get(context: Context): Reader = instance ?: synchronized(this) {
            instance ?: Reader(context.applicationContext).also { instance = it }
        }
    }
}
