package com.artifact.facsimile

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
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
 *     reset=1              forget the machine, every saved fax and the recents
 *     server=url           the server to register with
 *     name=… number=…      ask for a code, claim the number with it, and skip setup
 *     code=digits          the code to claim with; on an emulator it is
 *                          000000 when unset, the VERIFY_DEV_CODE of
 *                          server/.dev.vars.example
 *     skip_setup=1         do not open setup when there is no machine
 *     fake_machine=1       take a made-up claimed machine, offline (for screens, not sending)
 *     fake_numbers=1       give the machine (a made-up one, if none is claimed) a made-up account
 *                          of three addresses, an email the default and two phone numbers;
 *                          ADD NUMBER, MAKE DEFAULT and REMOVE then change it here, no server
 *     fixtures=1           put the bundled fixture faxes on the roll
 *     render_samples=1     render the renderer page's own samples
 *     print_fixture=1      print a fixture a few seconds after launch
 *     send_test=number     send a test fax with a photo through Sender
 *     pin_widget=1         ask the launcher to add the widget (system dialog)
 *     unprinted=1          give the faxes on the roll made-up print jobs, one in each state
 *     fake_printers=1      add three made-up printers (none reachable), the first the default, for screens
 *     net_printer=host:port  add a network NT-861 at that address, first and the default
 *                          (127.0.0.1:port after `adb reverse tcp:port tcp:port` is this Mac)
 *     net_test=1           then print a test sheet on it
 *     hd=1                 turn HD PREVIEWS on (0: off)
 *     on_screen=1          make ON SCREEN the default machine, after the printers above
 *     net_found=host:port  ADD MACHINE's network search, of that host only
 *     found=P1-85F9,+GB03,AirPods  ADD MACHINE's NEARBY list, made up (`+`: advertises a printer service;
 *                          `net:10.0.5.35` a network printer that answered); MYSELF's NEARBY shows it too, unscanned
 *     fake_machines=1      MYSELF's OTHER MACHINES, made up (no server)
 *     server_printer=1     keep a made-up printer by server (ADD BY SERVER), ID ep_EXAMPLEexample0123456789,
 *                          no server; =connected marks it seen. show=server_printer opens its page,
 *                          show=add_by_server ADD BY SERVER
 *     sent_fixtures=1      keep three made-up sent faxes, as Sender keeps them,
 *                          with each status (no server)
 *     roll=sent            open the roll on SENT
 *     render_manifest=url  check this renderer manifest instead of the server's
 *                          /render/api/<n>/manifest.json (a `wrangler dev` with a test form)
 *     form=stamp           open the FAX sheet on that form (a form id)
 *     re=… message=…       fill the FAX sheet's RE and MESSAGE
 *     to=NUMBER to_name=…  open the FAX sheet to that recipient
 *     send_again=n         open the FAX sheet with sent fax n (from 1, oldest first) attached, as SEND AGAIN does
 *     forward=n            open the FAX sheet with received fax n (from 1, oldest first) attached, as FORWARD does
 *     cover=1              and with a cover on, for send_again and forward
 *     form_swipe=0.5       leave the FAX sheet's FORM pager that far towards
 *                          the next page, as if held mid-swipe
 *     compose_photos=n     the FAX sheet opens with n sample photos attached (at most 4)
 *     compose_preview=n    and with photo n (from 1) open large, on its method's page
 *     compose_dither=name  the sample photos' dither method (atkinson, dbs, halftone, von-b, …; default von-b)
 *     compose_levels=1     the sample photos' AUTO LEVELS on
 *     compose_contrast=1   the sample photos' HIGH CONTRAST on
 *     compose_ratio=1:1    the sample photos' crop ratio (original, 1:1, 4:3, 3:4, 16:9, 9:16), centred
 *     compose_zoom=2       the sample photos' crop zoom, 1 to 3
 *     compose_crop=n       and with photo n (from 1) open on the CROP screen
 *     show=setup|compose|myself|widgets|widgets_short|machine|add_machine|add_by_server|server_printer|reader|number|add_number   open that screen
 *                          (myself is the FAX sheet to MYSELF, on its device list)
 *                          (setup is FAX NUMBER; machine is the first printer's page; printer = machine;
 *                          number is the first address's page that is not the default; add_number is ADD NUMBER)
 *                          (widgets_short: the top 160 rows of the latest fax)
 *
 * See android/README.md.
 */
object DebugHooks {
    /** What the next FAX sheet opens with (the form, re, message and form_swipe extras). */
    object Compose {
        var form: FaxForm? = null
        var re: String? = null
        var message: String? = null
        var swipe: Float? = null
        var to: Recipient? = null
        var cover = false
    }

    var skipSetup = false
        private set

    /** The sample photos the FAX sheet opens with (`compose_photos`); none outside debug runs. */
    var composePhotos: List<Bitmap> = emptyList()
        private set

    /** The sample photos' dither method and options (`compose_dither`, `compose_levels`, `compose_contrast`). */
    var composeDither: Dither.Choice = Dither.Choice()
        private set

    /** The photo the FAX sheet opens large, from 0 (`compose_preview`, from 1). */
    var composePreview: Int? = null
        private set

    /** The sent fax the FAX sheet opens with, from 0 (`send_again`, from 1). */
    var sendAgain: Int? = null
        private set

    /** The received fax the FAX sheet opens with, from 0 (`forward`, from 1). */
    var forward: Int? = null
        private set

    /** The sample photos' crop ratio and zoom (`compose_ratio`, `compose_zoom`), centred. */
    private var composeRatio = PhotoCrop.Ratio.ORIGINAL
    private var composeZoom = 1.0

    /** The sample photo the FAX sheet opens on the CROP screen, from 0 (`compose_crop`, from 1). */
    var composeCropOpen: Int? = null
        private set

    /** A sample photo's crop: [composeRatio] at [composeZoom], centred; the whole photo when neither is given. */
    fun composeCrop(source: Bitmap): PhotoCrop = PhotoCrop.centred(composeRatio, composeZoom, source.width, source.height)

    /** MYSELF's OTHER MACHINES, made up (`fake_machines`); null asks the server. */
    var accountMachines: List<AccountMachine>? = null
        private set

    val FAKE_MACHINES = listOf(
        AccountMachine("debug-desk", "Desk", "printer", null, "2026-12-19T09:12:00Z"),
        AccountMachine("debug-ipad", "Kitchen iPad", "tablet", null, "2026-12-18T20:40:00Z"),
    )

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    /** The `code` extra, or 000000 on an emulator when it is unset (a local Worker's dev code). */
    fun code(extra: String?, emulator: Boolean = isEmulator()): String? = extra ?: if (emulator) DEV_CODE else null

    const val DEV_CODE = "000000"

    /** The `fake_numbers` account: an email address the default, then two phone numbers (555 numbers, made up). */
    val FAKE_ACCOUNT = Account(
        "margot@example.com",
        listOf(
            LinkedNumber("margot@example.com", "7K3M9QXA2F", true),
            LinkedNumber("+1510555" + "0142", "Q4N8T2VB6R", false),
            LinkedNumber("+4420794" + "60958", "H6W2PZ9C4M", false),
        ),
    )

    /**
     * Greys to dither: a sky that darkens downwards, a shaded ball and bars
     * from light to dark, each photo a different count of bars. Kept between
     * light and dark grey, never black or white, so AUTO LEVELS shows.
     */
    fun samplePhotos(n: Int): List<Bitmap> = (0 until n.coerceIn(0, SharedContent.MAX_PHOTOS)).map { k ->
        val bitmap = Bitmap.createBitmap(900, 600, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        val sky = Paint().apply { shader = LinearGradient(0f, 0f, 0f, 600f, Color.rgb(215, 215, 215), Color.rgb(120, 120, 120), Shader.TileMode.CLAMP) }
        canvas.drawRect(0f, 0f, 900f, 600f, sky)
        val ball = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = RadialGradient(560f, 200f, 260f, Color.rgb(210, 210, 210), Color.rgb(50, 50, 50), Shader.TileMode.CLAMP)
        }
        canvas.drawCircle(640f, 300f, 200f, ball)
        val bars = 3 + k * 2
        for (i in 0 until bars) {
            val g = 190 - i * 140 / maxOf(1, bars - 1)
            canvas.drawRect(40f + i * 50, 120f + i * 30, 76f + i * 50, 560f, Paint().apply { color = Color.rgb(g, g, g) })
        }
        bitmap
    }

    fun isEmulator(): Boolean =
        Build.HARDWARE in setOf("ranchu", "goldfish") ||
            Build.FINGERPRINT.startsWith("generic") ||
            Build.PRODUCT.startsWith("sdk") || Build.PRODUCT.contains("_sdk")

    fun run(context: Context, machine: Machine, intent: Intent, show: (String) -> Unit) {
        val e = { key: String -> intent.getStringExtra(key) }
        if (e("reset") == "1") {
            machine.reset()
            logInfo(Tag.DEBUG, "Reset the machine and the roll")
        }
        skipSetup = e("skip_setup") == "1"
        e("render_manifest")?.let { RendererPackage.manifestOverride = it }
        Compose.form = FaxForm.of(e("form"))
        Compose.re = e("re")
        Compose.message = e("message")
        Compose.swipe = e("form_swipe")?.toFloatOrNull()
        Compose.to = e("to")?.let { Recipient(e("to_name"), it) }
        composePhotos = samplePhotos(e("compose_photos")?.toIntOrNull() ?: 0)
        composeDither = Dither.Choice(
            Dither.Method.fromWire(e("compose_dither")) ?: Dither.Method.DEFAULT,
            levels = e("compose_levels") == "1",
            contrast = e("compose_contrast") == "1",
        )
        composePreview = e("compose_preview")?.toIntOrNull()?.minus(1)
        composeRatio = PhotoCrop.Ratio.of(e("compose_ratio")) ?: PhotoCrop.Ratio.ORIGINAL
        composeZoom = e("compose_zoom")?.toDoubleOrNull() ?: 1.0
        composeCropOpen = e("compose_crop")?.toIntOrNull()?.minus(1)
        Compose.cover = e("cover") == "1"
        forward = e("forward")?.toIntOrNull()?.minus(1)
        sendAgain = e("send_again")?.toIntOrNull()?.minus(1)
        if (e("roll") == "sent") Roll.startMode = Roll.Mode.SENT
        if (e("fake_machine") == "1") {
            machine.adopt(MachineConfig(Servers.default, "MARGOT", "+15105550142", "debug-machine", "debug-token", handle = "7K3M9QXA2F"))
            logInfo(Tag.DEBUG, "Took a made-up machine")
        }
        if (e("fake_numbers") == "1") {
            if (machine.config.value?.isRegistered != true) {
                machine.adopt(MachineConfig(Servers.default, "MARGOT", FAKE_ACCOUNT.numbers[1].number, "debug-machine", "debug-token", handle = FAKE_ACCOUNT.numbers[1].handle))
            }
            machine.config.value?.let { machine.adopt(it.copy(account = FAKE_ACCOUNT)) }
            machine.offlineAccount = true
            logInfo(Tag.DEBUG, "Took a made-up account of ${FAKE_ACCOUNT.numbers.size} addresses")
        }
        if (e("fake_printers") == "1") {
            Printer.get(context).debugReplace(listOf(
                SavedPrinter("DC:0D:30:AA:01:04", "M02 Pro", PrinterTransport.LE, PrinterDialect.ESCPOS),
                SavedPrinter("DC:0D:30:AA:01:02", "TM-m30III", PrinterTransport.LE, PrinterDialect.ESCPOS, profile = PrinterProfile.TM_M30III),
                SavedPrinter("DC:0D:30:AA:01:03", "Stone Printer", PrinterTransport.CLASSIC, PrinterDialect.CAT, enabled = false),
            ), default = "DC:0D:30:AA:01:04")
            logInfo(Tag.DEBUG, "Took three made-up printers")
        }
        e("net_printer")?.let { text ->
            val parsed = NetPrinter.parseAddress(text)
            if (parsed == null) {
                logError(Tag.DEBUG, "net_printer: not an address")
            } else {
                val address = NetPrinter.formatAddress(parsed.first, parsed.second)
                val p = Printer.get(context)
                val rest = p.printers.value.filterNot { BackgroundPrinting.sameAddress(it.address, address) }
                p.debugReplace(listOf(SavedPrinter(address, "NT-861", PrinterTransport.NETWORK, PrinterDialect.ESCPOS, profile = PrinterProfile.NT861)) + rest, default = address)
                p.checkLater(address)
                logInfo(Tag.DEBUG, "Took a network printer at $address")
                if (e("net_test") == "1") {
                    CoroutineScope(SupervisorJob() + Dispatchers.Main).launch {
                        val ok = p.printTestSheet(address)
                        logInfo(Tag.DEBUG, "Net test sheet ${if (ok) "printed" else "failed"}")
                    }
                }
            }
        }
        e("hd")?.let { machine.setHdPreviews(it == "1") }
        if (e("on_screen") == "1") {
            Printer.get(context).setDefault(null)
            logInfo(Tag.DEBUG, "Default machine: ON SCREEN")
        }
        e("found")?.let { text -> Printer.get(context).debugFound(text.split(",")) }
        accountMachines = if (e("fake_machines") == "1") FAKE_MACHINES else null
        e("server_printer")?.let { mode ->
            val fake = ServerPrinter("debug-server-printer", ServerPrinterSetup.NAME, "ep_EXAMPLEexample0123456789", "https://facsimile.fyi", System.currentTimeMillis())
            ServerPrinters.get(context).debugReplace(listOf(fake), if (mode == "connected") mapOf(fake.id to "2026-12-20T12:00:00Z") else emptyMap())
            logInfo(Tag.DEBUG, "Kept a made-up printer by server")
        }
        e("net_found")?.let { text ->
            NetPrinter.parseAddress(text)?.let { (host, port) -> Printer.get(context).searchNetwork(listOf(host), port) }
        }
        val name = e("name")
        val number = e("number")
        val server = e("server") ?: machine.config.value?.server ?: Servers.default
        scope.launch {
            if (name != null && number != null) {
                skipSetup = true
                try {
                    val claimCode = code(e("code")) ?: throw IllegalStateException("set the code extra")
                    val sent = machine.requestCode(number, server)
                    machine.register(name, sent.number, server, if (sent.codeRequired) claimCode else null)
                    logInfo(Tag.DEBUG, "Registered from launch extras")
                    machine.startPolling()
                } catch (x: Exception) {
                    logError(Tag.DEBUG, "Register from extras failed: ${x.message}")
                }
            }
            if (e("fixtures") == "1") loadFixtures(context, machine)
            if (e("sent_fixtures") == "1") loadSentFixtures(machine)
            if (e("render_samples") == "1") renderSamples(context, machine)
            if (e("print_fixture") == "1") {
                delay(3_000)
                printFixture(context, machine)
            }
            if (e("unprinted") == "1") {
                // One print job in each state, newest fax first, for the roll's status lines.
                machine.reload()
                val p = Printer.get(context)
                val first = p.printers.value.firstOrNull()
                val at = first?.address
                val name = first?.displayName ?: "M02 Pro"
                val states = listOf(
                    PrintJob(PrintJob.State.PRINTED, at, name, at = System.currentTimeMillis(), tries = 1),
                    PrintJob(PrintJob.State.WAITING, at, name, reason = "NO PAPER OR LID OPEN", tries = 1),
                    PrintJob(PrintJob.State.PRINTING, at, name),
                    PrintJob(),
                    PrintJob(PrintJob.State.WAITING, at, name, held = true, reason = "DISCONNECTED", tries = 1),
                    PrintJob(PrintJob.State.UNCONFIRMED, at, name, reason = "NO ANSWER", at = System.currentTimeMillis() - 86_400_000, tries = 1),
                    PrintJob(PrintJob.State.FAILED, reason = "FAX UNREADABLE", tries = 1),
                )
                val faxes = machine.faxes.value.sortedByDescending { it.receivedAt }
                p.debugSetJobs(PrintJobs(faxes.mapIndexed { i, f -> f.id to states[i % states.size] }.toMap()))
                logInfo(Tag.DEBUG, "Made up print jobs for ${faxes.size} faxes")
            }
            e("send_test")?.let { sendTest(it, machine) }
            e("progress")?.let { sampleProgress(context, it) }
            if (e("pin_widget") == "1") {
                val ok = androidx.glance.appwidget.GlanceAppWidgetManager(context)
                    .requestPinGlanceAppWidget(FaxWidgetReceiver::class.java)
                logInfo(Tag.DEBUG, "Asked the launcher to pin the widget: $ok")
            }
            if (sendAgain != null) show("send_again")
            if (forward != null) show("forward")
            e("show")?.let { s ->
                if (s == "myself") {
                    // The FAX sheet to this machine's own number with no device picked opens on the device list.
                    Compose.to = machine.config.value?.number?.let { Recipient(Recipient.MYSELF_NAME, it) }
                    show("compose")
                } else {
                    show(s)
                }
            }
        }
    }

    /**
     * progress=send,print (or sent, send_failed, waiting, printed, unconfirmed, failed): sample fax progress
     * notifications with made-up names, for screenshots (live-activities plan). Print ones post
     * at the print notification's ID, so the last print named shows.
     */
    fun sampleProgress(context: Context, which: String) {
        val to = FaxProgress.to("Margot")
        val from = FaxProgress.from("Margot", null)
        for (w in which.split(",")) {
            val job = { s: PrintJob.State, reason: String? -> PrintJob(state = s, printerName = "Kitchen", reason = reason, tries = 1) }
            when (w) {
                "send" -> FaxProgressNotifications.sending(context, to)
                "sent" -> FaxProgressNotifications.sendEnded(context, to, FaxProgress.sent("FX-000025"))
                "send_failed" -> FaxProgressNotifications.sendEnded(context, to, FaxProgress.sendFailed("NO MACHINE ANSWERS TO ~7K3M9QXA2F."))
                "waiting", "print", "printed", "unconfirmed", "failed" -> {
                    val state = FaxProgress.state(when (w) {
                        "waiting" -> job(PrintJob.State.WAITING, null)
                        "unconfirmed" -> job(PrintJob.State.UNCONFIRMED, null)
                        "print" -> job(PrintJob.State.PRINTING, null)
                        "printed" -> job(PrintJob.State.PRINTED, null)
                        else -> job(PrintJob.State.FAILED, "NO PAPER OR LID OPEN")
                    })
                    val n = FaxProgressNotifications.build(context, "printing", FaxProgress.Kind.PRINT, from, state)
                    context.getSystemService(android.app.NotificationManager::class.java).notify(PrintNotification.ID, n)
                }
            }
        }
        logInfo(Tag.DEBUG, "Posted sample progress: $which")
    }

    /** Three sent faxes as Sender keeps them, one PRINTED, one to two recipients VIEWED and DELIVERED, one to UNCLAIMED and WAITING; drawn when SENT shows. */
    fun loadSentFixtures(machine: Machine) {
        val config = machine.config.value
        val from = config?.fromParty() ?: Party("MARGOT", SentStatus.mask("+15105550142"), null)
        val image = Bitmap.createBitmap(900, 500, Bitmap.Config.ARGB_8888)
        Canvas(image).apply {
            drawColor(Color.WHITE)
            val paint = Paint().apply { color = Color.BLACK }
            for (i in 0 until 9) drawRect(40f + i * 95, 40f + i * 40, 100f + i * 95, 460f, paint)
        }
        val jpeg = listOfNotNull(ImageScaler.jpeg(image))
        val now = System.currentTimeMillis()
        val fixtures = listOf(
            Triple(
                SentFax("sent-fixture-1", "FX-000101", now - 7_200_000, from, 0,
                    listOf(SentRecipient("+14155550188", "Dan", DeliveryStatus.PRINTED, viewedAt = now - 7_000_000, printedAt = now - 6_900_000))),
                Payload.html(FaxForm.form("standard"), "Lunch", "Noon at the usual place.\nBring the map.", 0), emptyList(),
            ),
            Triple(
                SentFax("sent-fixture-2", "FX-000102", now - 1_800_000, from, jpeg.size,
                    listOf(SentRecipient("~7K3M9QXA2F", "Margot", DeliveryStatus.VIEWED, viewedAt = now - 1_500_000), SentRecipient("+14155550123", "Theo", DeliveryStatus.OK))),
                Payload.html(FaxForm.form("stamp"), "Bars", "Nine bars of black.", jpeg.size), jpeg,
            ),
            Triple(
                SentFax("sent-fixture-3", "FX-000103", now - 60_000, from, 0,
                    listOf(SentRecipient("+14155550199", null, DeliveryStatus.UNCLAIMED), SentRecipient("~4QP7ZX2M9K", "June", DeliveryStatus.WAITING))),
                Payload.html(FaxForm.NONE, null, "Is this thing on?", 0), emptyList(),
            ),
        )
        val have = machine.sentStore.list().map { it.id }.toSet()
        for ((fax, html, jpegs) in fixtures) if (fax.id !in have) machine.sentStore.save(fax, html, jpegs)
        machine.reloadSent()
        logInfo(Tag.DEBUG, "Kept ${fixtures.size} sent fixtures")
    }

    private fun fixtureNames(context: Context): List<String> =
        context.assets.list("fixtures").orEmpty().filter { it.endsWith(".png") }.sorted()

    fun loadFixtures(context: Context, machine: Machine) {
        val names = fixtureNames(context)
        val base = System.currentTimeMillis() - 3_600_000
        names.forEachIndexed { i, file ->
            val id = "fixture-${i + 1}"
            if (machine.store.contains(id)) return@forEachIndexed
            val bytes = context.assets.open("fixtures/$file").use { it.readBytes() }
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
            machine.store.saveFax(id, bytes, opts.outWidth, opts.outHeight, "FX-00000${i + 1}", Party("MARGOT", null, "7K3M9QXA2F"), null, base + i * 60_000L)
        }
        machine.reload()
        machine.refreshWidgets()
        logInfo(Tag.DEBUG, "Loaded ${names.size} fixtures; roll has ${machine.faxes.value.size}")
    }

    /** Renders each of `window.facsimileSamples` through the path a received transmission takes, minus the server. */
    suspend fun renderSamples(context: Context, machine: Machine) {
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
                    machine.store.remove(id)
                    val saved = machine.store.saveFax(
                        id, r.png, r.bitmap.width, r.bitmap.height,
                        transmission.optStringOrNull("ref"), Party(name.uppercase(), null), null,
                    )
                    logInfo(Tag.DEBUG, "Rendered sample $name: ${saved.width}x${saved.height}")
                } catch (x: Exception) {
                    logError(Tag.DEBUG, "Sample $name failed: ${x.message}")
                }
            }
            machine.reload()
            machine.refreshWidgets()
        } catch (x: Exception) {
            logError(Tag.DEBUG, "Samples failed: ${x.message}")
        }
    }

    fun printFixture(context: Context, machine: Machine) {
        val file = fixtureNames(context).firstOrNull() ?: return
        val bytes = context.assets.open("fixtures/$file").use { it.readBytes() }
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
        val id = "print-${System.currentTimeMillis() / 1000}"
        val saved = machine.store.saveFax(id, bytes, opts.outWidth, opts.outHeight, "FX-TEST", Party("MARGOT", null), null)
        logInfo(Tag.DEBUG, "Printing fixture as $id")
        machine.arrive(saved)
        machine.refreshWidgets()
    }

    /** A fax with a test photo (bars of black), sent as the FAX sheet sends one. */
    suspend fun sendTest(raw: String, machine: Machine) {
        val number = PhoneNumber.address(raw, machine.region())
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
            val sent = Sender(machine.config.value, machine.sentStore).send(listOf(number), FaxForm.form("stamp"), "TEST", "A TEST FROM THE ANDROID MACHINE.", listOf(image))
            machine.remember(Recipient(null, number))
            machine.reloadSent()
            logInfo(Tag.DEBUG, "send_test sent ref ${sent.ref}, recipients ${sent.recipients.map { it.status }}")
        } catch (x: Exception) {
            logError(Tag.DEBUG, "send_test failed: ${x.message}")
        }
    }
}
