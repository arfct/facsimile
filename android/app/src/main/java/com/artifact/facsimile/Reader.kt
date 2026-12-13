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
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.net.UnknownServiceException
import java.util.UUID

/** Setting up the reader failed; [message] is for the sheet, in its capitals. */
class ReaderFailure(message: String) : Exception(message)

/**
 * A CrossPoint e-reader that shows this machine's newest fax as its sleep
 * screen (docs/plans/2026-12-13-crosspoint.md). The phone installs the
 * reader's plugin over its file-transfer server, then uploads a page to the
 * server after each fax; the reader downloads it each time it sleeps.
 * One reader per machine.
 */
class Reader private constructor(private val app: Context) {
    private val prefs = app.getSharedPreferences("reader", Context.MODE_PRIVATE)

    private val _isSetUp = MutableStateFlow(prefs.getBoolean(KEY_ON, false))
    val isSetUp: StateFlow<Boolean> = _isSetUp.asStateFlow()

    /** The host the reader was last installed at, for the sheet's field. */
    val host: String get() = prefs.getString(KEY_HOST, null) ?: DEFAULT_HOST

    private fun setUp(on: Boolean, host: String? = null) {
        prefs.edit().apply {
            putBoolean(KEY_ON, on)
            if (host != null) putString(KEY_HOST, host)
        }.apply()
        _isSetUp.value = on
    }

    // Setup

    /**
     * Gets a reader token from the server and installs the plugin on the
     * reader at [rawHost], which is in File Transfer on this Wi-Fi network:
     * `/plugins/facsimile/` with device.json, README.md and config.json. Then
     * sends the newest saved fax, if there is one, so the next sleep shows it.
     */
    suspend fun install(rawHost: String) {
        val config = Machine.get(app).config.value
        val id = config?.machineId
        if (config == null || id == null || !config.isRegistered) throw ReaderFailure("SET UP THE MACHINE FIRST.")
        val host = ReaderPage.host(rawHost) ?: throw ReaderFailure("WRITE THE READER'S ADDRESS.")
        val token = try {
            ApiClient(config.server, config.token).addReader(id)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.READER, "Reader token failed: ${e.message}")
            throw ReaderFailure("THE SERVER DID NOT ANSWER. TRY AGAIN.")
        }
        val base = "http://$host"
        try {
            mkdir(base, "plugins", "/")
            mkdir(base, "facsimile", "/plugins")
            val files = listOf(
                "device.json" to asset("device.json"),
                "README.md" to asset("README.md"),
                "config.json" to ReaderPage.configJson(config.server.trimEnd('/'), token).toByteArray(),
            )
            for ((name, bytes) in files) upload(base, "/plugins/facsimile", name, bytes)
        } catch (e: CancellationException) {
            throw e
        } catch (e: UnknownServiceException) {
            // Cleartext refused: only crosspoint.local is allowed (network_security_config.xml).
            logError(Tag.READER, "Install refused: ${e.message}")
            throw ReaderFailure("ONLY CROSSPOINT.LOCAL WORKS AS THE ADDRESS.")
        } catch (e: ReaderFailure) {
            throw e
        } catch (e: Exception) {
            logError(Tag.READER, "Install failed at $host: ${e.message}")
            throw ReaderFailure("NO READER AT ${host.uppercase()}. IS FILE TRANSFER OPEN, ON THIS WI-FI NETWORK?")
        }
        setUp(true, host)
        logInfo(Tag.READER, "Installed the plugin at $host")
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
                throw ReaderFailure("THE SERVER DID NOT ANSWER. TRY AGAIN.")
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
     * A fax saved before the reader was set up, from its saved PNG (rendered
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
                // Removed elsewhere, or set up again on another phone: stop sending.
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

    // The reader's file-transfer server (CrossPoint docs/webserver-endpoints.md)

    // The plugin's files in the APK's assets, bundled at build time from
    // /crosspoint/plugin (the canonical copy; see bundleCrossPoint in
    // app/build.gradle.kts).
    private fun asset(name: String): ByteArray = app.assets.open("crosspoint/plugin/$name").use { it.readBytes() }

    /** `POST /mkdir`; a 400 is the folder being there already. */
    private suspend fun mkdir(base: String, name: String, path: String) {
        val form = "name=${URLEncoder.encode(name, "UTF-8")}&path=${URLEncoder.encode(path, "UTF-8")}"
        val status = post("$base/mkdir", form.toByteArray(), "application/x-www-form-urlencoded")
        if (status !in 200..299 && status != 400) throw IOException("mkdir $path/$name: $status")
    }

    /** `POST /upload`, multipart, the file in the field `file`. */
    private suspend fun upload(base: String, path: String, name: String, bytes: ByteArray) {
        val boundary = "facsimile-" + UUID.randomUUID().toString()
        val body = ByteArrayOutputStream().apply {
            write("--$boundary\r\nContent-Disposition: form-data; name=\"file\"; filename=\"$name\"\r\nContent-Type: application/octet-stream\r\n\r\n".toByteArray())
            write(bytes)
            write("\r\n--$boundary--\r\n".toByteArray())
        }.toByteArray()
        val status = post("$base/upload?path=$path&overwrite=1", body, "multipart/form-data; boundary=$boundary")
        if (status !in 200..299) throw IOException("upload $name: $status")
    }

    private suspend fun post(url: String, body: ByteArray, contentType: String): Int = withContext(Dispatchers.IO) {
        val connection = URL(url).openConnection() as HttpURLConnection
        try {
            connection.requestMethod = "POST"
            connection.connectTimeout = 10_000
            connection.readTimeout = 20_000
            connection.useCaches = false
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", contentType)
            connection.setFixedLengthStreamingMode(body.size)
            connection.outputStream.use { it.write(body) }
            val status = connection.responseCode
            runCatching { (if (status >= 400) connection.errorStream else connection.inputStream)?.use { it.readBytes() } }
            status
        } finally {
            connection.disconnect()
        }
    }

    companion object {
        /** The reader's name on the network. The only host cleartext is allowed to. */
        const val DEFAULT_HOST = "crosspoint.local"
        private const val KEY_ON = "on"
        private const val KEY_HOST = "host"

        @Volatile private var instance: Reader? = null

        fun get(context: Context): Reader = instance ?: synchronized(this) {
            instance ?: Reader(context.applicationContext).also { instance = it }
        }
    }
}
