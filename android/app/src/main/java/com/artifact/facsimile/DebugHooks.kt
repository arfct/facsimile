package com.artifact.facsimile

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.os.Build
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

/**
 * Debug-build hooks, the Android form of iOS's FACSIMILE_* environment
 * variables. Pass them as string extras to MainActivity:
 *
 *     adb shell am start -n com.artifact.facsimile/.MainActivity \
 *       -e reset 1 -e name MARGOT -e number +15105550142 -e server http://10.0.2.2:8791
 *
 *     reset=1              forget the station, every saved fax and the recents
 *     server=url           the server to register with
 *     name=… number=…      ask for a code, claim the number with it, and skip setup
 *     code=digits          the code to claim with; on an emulator it is
 *                          000000 when unset, the VERIFY_DEV_CODE of
 *                          server/.dev.vars.example
 *     skip_setup=1         do not open setup when there is no station
 *     fake_station=1       take a made-up claimed station, offline (for screens, not sending)
 *     fixtures=1           put the bundled fixture faxes on the roll
 *     render_samples=1     render the renderer page's own samples
 *     print_fixture=1      print a fixture a few seconds after launch
 *     send_test=number     send a test fax with a photo through Sender
 *     pin_widget=1         ask the launcher to add the widget (system dialog)
 *     unprinted=1          mark the newest fax on the roll as not printed
 *     show=setup|compose|widgets|widgets_short|printer   open that screen
 *                          (widgets_short: the top 160 rows of the latest fax)
 *
 * See android/README.md.
 */
object DebugHooks {
    var skipSetup = false
        private set

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    /** The `code` extra, or 000000 on an emulator when it is unset (a local Worker's dev code). */
    fun code(extra: String?, emulator: Boolean = isEmulator()): String? = extra ?: if (emulator) DEV_CODE else null

    const val DEV_CODE = "000000"

    fun isEmulator(): Boolean =
        Build.HARDWARE in setOf("ranchu", "goldfish") ||
            Build.FINGERPRINT.startsWith("generic") ||
            Build.PRODUCT.startsWith("sdk") || Build.PRODUCT.contains("_sdk")

    fun run(context: Context, station: Station, intent: Intent, show: (String) -> Unit) {
        val e = { key: String -> intent.getStringExtra(key) }
        if (e("reset") == "1") {
            station.reset()
            logInfo(Tag.DEBUG, "Reset the station and the roll")
        }
        skipSetup = e("skip_setup") == "1"
        if (e("fake_station") == "1") {
            station.adopt(StationConfig(Servers.default, "MARGOT", "+151****0142", "debug-station", "debug-token", handle = "7K3M9QXA2F"))
            logInfo(Tag.DEBUG, "Took a made-up station")
        }
        val name = e("name")
        val number = e("number")
        val server = e("server") ?: station.config.value?.server ?: Servers.default
        scope.launch {
            if (name != null && number != null) {
                skipSetup = true
                try {
                    val claimCode = code(e("code")) ?: throw IllegalStateException("set the code extra")
                    val sent = station.requestCode(number, server)
                    station.register(name, sent.number, server, if (sent.codeRequired) claimCode else null)
                    logInfo(Tag.DEBUG, "Registered from launch extras")
                    station.startPolling()
                } catch (x: Exception) {
                    logError(Tag.DEBUG, "Register from extras failed: ${x.message}")
                }
            }
            if (e("fixtures") == "1") loadFixtures(context, station)
            if (e("render_samples") == "1") renderSamples(context, station)
            if (e("print_fixture") == "1") {
                delay(3_000)
                printFixture(context, station)
            }
            if (e("unprinted") == "1") {
                station.store.latest()?.let { station.store.setUnprinted(it.id, true) }
                station.reload()
                logInfo(Tag.DEBUG, "Marked the newest fax not printed")
            }
            e("send_test")?.let { sendTest(it, station) }
            if (e("pin_widget") == "1") {
                val ok = androidx.glance.appwidget.GlanceAppWidgetManager(context)
                    .requestPinGlanceAppWidget(FaxWidgetReceiver::class.java)
                logInfo(Tag.DEBUG, "Asked the launcher to pin the widget: $ok")
            }
            e("show")?.let(show)
        }
    }

    private fun fixtureNames(context: Context): List<String> =
        context.assets.list("fixtures").orEmpty().filter { it.endsWith(".png") }.sorted()

    fun loadFixtures(context: Context, station: Station) {
        val names = fixtureNames(context)
        val base = System.currentTimeMillis() - 3_600_000
        names.forEachIndexed { i, file ->
            val id = "fixture-${i + 1}"
            if (station.store.contains(id)) return@forEachIndexed
            val bytes = context.assets.open("fixtures/$file").use { it.readBytes() }
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
            station.store.saveFax(id, bytes, opts.outWidth, opts.outHeight, "FX-00000${i + 1}", Party("MARGOT", null, "7K3M9QXA2F"), null, base + i * 60_000L)
        }
        station.reload()
        station.refreshWidgets()
        logInfo(Tag.DEBUG, "Loaded ${names.size} fixtures; roll has ${station.faxes.value.size}")
    }

    /** Renders each of `window.facsimileSamples` through the path a received transmission takes, minus the server. */
    suspend fun renderSamples(context: Context, station: Station) {
        try {
            val samples = JSONObject(FaxRenderer.evaluate(context, "window.facsimileSamples || {}"))
            val names = samples.keys().asSequence().sorted().toList()
            logInfo(Tag.DEBUG, "Renderer samples: ${names.joinToString(",")}")
            for (name in names) {
                val sample = samples.optJSONObject(name) ?: continue
                val transmission = sample.optJSONObject("transmission") ?: continue
                val id = "sample-$name"
                transmission.put("id", id)
                val photosJson = sample.optJSONArray("photos") ?: JSONArray()
                val photos = (0 until photosJson.length()).map { photosJson.getString(it) }
                try {
                    val r = FaxRenderer.render(context, transmission, photos)
                    station.store.remove(id)
                    val saved = station.store.saveFax(
                        id, r.png, r.bitmap.width, r.bitmap.height,
                        transmission.optStringOrNull("ref"), Party(name.uppercase(), null), null,
                    )
                    logInfo(Tag.DEBUG, "Rendered sample $name: ${saved.width}x${saved.height}")
                } catch (x: Exception) {
                    logError(Tag.DEBUG, "Sample $name failed: ${x.message}")
                }
            }
            station.reload()
            station.refreshWidgets()
        } catch (x: Exception) {
            logError(Tag.DEBUG, "Samples failed: ${x.message}")
        }
    }

    fun printFixture(context: Context, station: Station) {
        val file = fixtureNames(context).firstOrNull() ?: return
        val bytes = context.assets.open("fixtures/$file").use { it.readBytes() }
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
        val id = "print-${System.currentTimeMillis() / 1000}"
        val saved = station.store.saveFax(id, bytes, opts.outWidth, opts.outHeight, "FX-TEST", Party("MARGOT", null), null)
        logInfo(Tag.DEBUG, "Printing fixture as $id")
        station.arrive(saved)
        station.refreshWidgets()
    }

    /** A fax with a test photo (bars of black), sent as the FAX sheet sends one. */
    suspend fun sendTest(raw: String, station: Station) {
        val number = PhoneNumber.address(raw, station.region())
        if (number == null) {
            logError(Tag.DEBUG, "send_test: not a number")
            return
        }
        val image = Bitmap.createBitmap(900, 600, Bitmap.Config.ARGB_8888)
        Canvas(image).apply {
            drawColor(Color.WHITE)
            val paint = Paint().apply { color = Color.BLACK }
            for (i in 0 until 9) drawRect(40f + i * 95, 60f + i * 50, 100f + i * 95, 540f, paint)
        }
        try {
            val sent = Sender(station.config.value).send(listOf(number), FaxForm.STAMP, "TEST", "A TEST FROM THE ANDROID STATION.", listOf(image))
            station.remember(Recipient(null, number))
            logInfo(Tag.DEBUG, "send_test sent ref ${sent.ref}, recipients ${sent.recipients.map { it.status }}")
        } catch (x: Exception) {
            logError(Tag.DEBUG, "send_test failed: ${x.message}")
        }
    }
}
