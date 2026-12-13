package com.artifact.facsimile

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.os.ParcelUuid
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

enum class PrinterTransport(val label: String) { LE("LOW ENERGY"), CLASSIC("CLASSIC") }

enum class PrinterDialect(val label: String) { CAT("CAT"), ESCPOS("ESC/POS") }

/** The one printer attached to this phone. */
data class SavedPrinter(
    val address: String,
    val name: String,
    val transport: PrinterTransport,
    val dialect: PrinterDialect? = null,
    /** ESC/POS taken from silence: asked again on the next connection. */
    val guessed: Boolean = false,
    /** The model, by its name: see [PrinterProfile.forName]. */
    val profile: PrinterProfile = PrinterProfile.forName(name),
)

/**
 * Names cat printers advertise: "printer" covers the CTP500's "Stone Printer", "Mini Printer"
 * and the like (the list in CTP500-Print-Server's printers.py), plus CTP, CorePrint, YHK and P1-.
 */
internal fun looksLikePrinter(name: String?): Boolean {
    if (name.isNullOrBlank()) return false
    val n = name.lowercase()
    return listOf("printer", "ctp", "coreprint", "core print", "yhk").any { it in n } ||
        PrinterProfile.forName(name) != PrinterProfile.CTP500
}

/** A device the scan found. [likely] when it advertises the printer service or a printer's name. */
data class FoundDevice(val address: String, val name: String, val transport: PrinterTransport, val likely: Boolean)

data class PrinterStatus(val phase: Phase = Phase.IDLE, val message: String? = null) {
    enum class Phase { IDLE, CONNECTING, CONNECTED, PRINTING, FAILED }

    val label: String get() = when (phase) {
        Phase.IDLE -> "NOT CONNECTED"
        Phase.CONNECTING -> "CONNECTING"
        Phase.CONNECTED -> "CONNECTED"
        Phase.PRINTING -> "PRINTING"
        Phase.FAILED -> "NOT PRINTING: ${message.orEmpty().uppercase()}"
    }
}

/**
 * Prints received faxes on a CTP500 receipt printer: the cat dialect over
 * Bluetooth Low Energy, or either dialect over Classic RFCOMM, as
 * docs/plans/2026-12-12-receipt-printers.md lays out. One printer per phone.
 * A fax that does not print is marked unprinted and printed, oldest first,
 * the next time the printer connects.
 */
@SuppressLint("MissingPermission")
class Printer private constructor(private val app: Context) {
    private val prefs = app.getSharedPreferences("printer", Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val jobs = Mutex()
    private var link: PrinterLink? = null
    private var idleClose: Job? = null

    private val _saved = MutableStateFlow(load())
    val saved: StateFlow<SavedPrinter?> = _saved.asStateFlow()

    private val _status = MutableStateFlow(PrinterStatus())
    val status: StateFlow<PrinterStatus> = _status.asStateFlow()

    private val _found = MutableStateFlow<List<FoundDevice>>(emptyList())
    val found: StateFlow<List<FoundDevice>> = _found.asStateFlow()

    private val _scanning = MutableStateFlow(false)
    val scanning: StateFlow<Boolean> = _scanning.asStateFlow()

    val isAttached: Boolean get() = _saved.value != null

    private val adapter: BluetoothAdapter?
        get() = (app.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

    val hasBluetooth: Boolean get() = adapter != null
    val isBluetoothOn: Boolean get() = runCatching { adapter?.isEnabled == true }.getOrDefault(false)

    fun hasPermission(): Boolean = PERMISSIONS.all { app.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    // Saving

    private fun load(): SavedPrinter? {
        val address = prefs.getString("address", null) ?: return null
        return SavedPrinter(
            address = address,
            name = prefs.getString("name", null) ?: address,
            transport = runCatching { PrinterTransport.valueOf(prefs.getString("transport", "") ?: "") }.getOrDefault(PrinterTransport.LE),
            dialect = prefs.getString("dialect", null)?.let { runCatching { PrinterDialect.valueOf(it) }.getOrNull() },
            guessed = prefs.getBoolean("guessed", false),
        ).let { p ->
            prefs.getString("profile", null)?.let { runCatching { PrinterProfile.valueOf(it) }.getOrNull() }?.let { p.copy(profile = it) } ?: p
        }
    }

    private fun save(p: SavedPrinter?) {
        prefs.edit().clear().apply {
            if (p != null) {
                putString("address", p.address)
                putString("name", p.name)
                putString("transport", p.transport.name)
                p.dialect?.let { putString("dialect", it.name) }
                putBoolean("guessed", p.guessed)
                putString("profile", p.profile.name)
            }
        }.apply()
        _saved.value = p
    }

    // Scanning: Low Energy devices nearby, and Classic devices already paired.

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) = add(result)
        override fun onBatchScanResults(results: MutableList<ScanResult>) = results.forEach(::add)
        override fun onScanFailed(errorCode: Int) {
            logError(Tag.PRINTER, "Scan failed: $errorCode")
            _scanning.value = false
        }

        private fun add(r: ScanResult) {
            val uuids = r.scanRecord?.serviceUuids.orEmpty()
            val name = r.scanRecord?.deviceName ?: runCatching { r.device.name }.getOrNull()
            val likely = uuids.any { it in SERVICE_UUIDS } || looksLikePrinter(name)
            if (name.isNullOrBlank() && !likely) return
            remember(FoundDevice(r.device.address, name ?: r.device.address, PrinterTransport.LE, likely))
        }
    }

    private fun remember(d: FoundDevice) {
        val list = _found.value
        if (list.any { it.address == d.address && it.transport == d.transport }) return
        _found.value = (list + d).sortedWith(compareByDescending<FoundDevice> { it.likely }.thenBy { it.name })
    }

    private var scanJob: Job? = null

    fun startScan() {
        val a = adapter ?: return
        if (!hasPermission() || !isBluetoothOn) return
        stopScan()
        _found.value = emptyList()
        runCatching {
            a.bondedDevices.orEmpty().forEach { d ->
                val name = runCatching { d.name }.getOrNull() ?: d.address
                val likely = looksLikePrinter(name)
                if (d.type == BluetoothDevice.DEVICE_TYPE_CLASSIC || d.type == BluetoothDevice.DEVICE_TYPE_DUAL) {
                    remember(FoundDevice(d.address, name, PrinterTransport.CLASSIC, likely))
                }
            }
        }
        val scanner = a.bluetoothLeScanner ?: return
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build()
        runCatching { scanner.startScan(null, settings, scanCallback) }.onFailure {
            logError(Tag.PRINTER, "Scan could not start: ${it.message}")
            return
        }
        _scanning.value = true
        scanJob = scope.launch {
            delay(12_000)
            stopScan()
        }
    }

    fun stopScan() {
        scanJob?.cancel()
        scanJob = null
        if (_scanning.value) runCatching { adapter?.bluetoothLeScanner?.stopScan(scanCallback) }
        _scanning.value = false
    }

    // Choosing, connecting, forgetting

    /**
     * Attaches [device], and unless [connect] is false (the Printer page
     * associates it as a companion device first, while it still advertises),
     * connects and finds out which dialect it speaks.
     */
    fun choose(device: FoundDevice, connect: Boolean = true) {
        stopScan()
        scope.launch {
            jobs.withLock { disconnect() }
            save(SavedPrinter(device.address, device.name, device.transport))
            if (connect) connect()
        }
    }

    fun forget() {
        stopScan()
        scope.launch {
            jobs.withLock { disconnect() }
            save(null)
            _status.value = PrinterStatus()
            // No background printing for a printer that is gone.
            PrinterCompanion.get(app).forget()
            // Nothing to print on any more: no fax is waiting for it.
            val machine = Machine.get(app)
            machine.faxes.value.filter { it.unprinted }.forEach { machine.store.setUnprinted(it.id, false) }
            machine.reload()
        }
    }

    /** Connects, then prints what is waiting, oldest first. */
    suspend fun connect(): Boolean {
        if (_saved.value == null) return false
        val ok = jobs.withLock {
            try {
                ensureLink()
                _status.value = PrinterStatus(PrinterStatus.Phase.CONNECTED)
                true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                fail(e)
                false
            }
        }
        if (ok) printUnprinted()
        return ok
    }

    /**
     * Prints every fax waiting, from a service or a worker with no activity
     * running: connects only when something waits, and with [close] lets go
     * of the printer after, so it advertises again. Returns true when nothing
     * is left waiting.
     */
    suspend fun printWaiting(close: Boolean): Boolean {
        val machine = Machine.get(app)
        machine.reload()
        if (machine.faxes.value.none { it.unprinted }) return true
        if (_saved.value == null || !hasPermission() || !isBluetoothOn) return false
        try {
            connect()
        } finally {
            if (close) jobs.withLock { disconnect() }
        }
        machine.reload()
        return machine.faxes.value.none { it.unprinted }
    }

    /** Lets go of the printer, once any print running is done. */
    fun release() {
        scope.launch { jobs.withLock { disconnect() } }
    }

    /** Connects, outside any screen's lifetime. */
    fun connectLater() {
        scope.launch { connect() }
    }

    /** On opening the app: connects only when a fax is waiting to be printed. */
    fun connectIfWaiting() {
        if (_saved.value == null || !hasPermission() || !isBluetoothOn) return
        if (Machine.get(app).faxes.value.none { it.unprinted }) return
        scope.launch { connect() }
    }

    private fun disconnect() {
        idleClose?.cancel()
        link?.close()
        link = null
        if (_status.value.phase != PrinterStatus.Phase.FAILED) _status.value = PrinterStatus()
    }

    private fun fail(e: Exception) {
        val message = (e as? PrinterException)?.message ?: e.message ?: e.javaClass.simpleName
        logError(Tag.PRINTER, "Failed: $message")
        link?.close()
        link = null
        _status.value = PrinterStatus(PrinterStatus.Phase.FAILED, message)
    }

    /** The open link, opening it (and detecting the dialect) if need be. Call holding [jobs]. */
    private suspend fun ensureLink(): Pair<PrinterLink, PrinterDialect> {
        val p = _saved.value ?: throw PrinterException("no printer")
        val current = link
        if (current != null && p.dialect != null) return current to p.dialect
        val a = adapter ?: throw PrinterException("this phone has no Bluetooth")
        if (!hasPermission()) throw PrinterException("Bluetooth is not allowed")
        if (!isBluetoothOn) throw PrinterException("Bluetooth is off")
        _status.value = PrinterStatus(PrinterStatus.Phase.CONNECTING)
        val device = a.getRemoteDevice(p.address)
        val l = when (p.transport) {
            PrinterTransport.LE -> BleLink(app, device)
            PrinterTransport.CLASSIC -> RfcommLink(a, device)
        }
        l.profile = p.profile
        l.open()
        link = l
        val dialect = when {
            // Phomemos and the NT-861 speak only ESC/POS: never asked in the cat dialect.
            p.profile.escPosOnly || (l is BleLink && l.isEscPos) -> PrinterDialect.ESCPOS
            p.transport == PrinterTransport.LE && !(l is BleLink && l.isUart) -> PrinterDialect.CAT
            p.dialect == PrinterDialect.CAT && !p.guessed -> PrinterDialect.CAT
            else -> detect(l)
        }
        val guessed = p.transport == PrinterTransport.CLASSIC && dialect == PrinterDialect.ESCPOS && !p.profile.escPosOnly
        if (dialect != p.dialect || guessed != p.guessed) {
            save(p.copy(dialect = dialect, guessed = guessed))
        }
        logInfo(Tag.PRINTER, "Connected to ${p.name} over ${p.transport.label}, ${dialect.label}, ${p.profile.label}")
        return l to dialect
    }

    /** Asks in the cat dialect, twice; an answer means cat, silence ESC/POS. CTP500-Print-Server's _detect. */
    private suspend fun detect(l: PrinterLink): PrinterDialect {
        for (timeout in longArrayOf(1_500, 2_500)) {
            if (CatProtocol.isStateReply(l.request(CatProtocol.stateRequest(), timeout))) return PrinterDialect.CAT
        }
        return PrinterDialect.ESCPOS
    }

    private fun scheduleClose() {
        idleClose?.cancel()
        idleClose = scope.launch {
            delay(IDLE_CLOSE_MS)
            jobs.withLock { disconnect() }
        }
    }

    // Printing

    /** Prints packed rows. Throws on failure. Call holding [jobs]. */
    private suspend fun send(rows: ByteArray, height: Int) {
        idleClose?.cancel()
        val (l, dialect) = ensureLink()
        _status.value = PrinterStatus(PrinterStatus.Phase.PRINTING)
        when (dialect) {
            PrinterDialect.CAT -> {
                // Out of paper or an open lid would swallow the job without a word.
                val flags = CatProtocol.stateFlags(l.request(CatProtocol.stateRequest(), 1_500))
                if (flags != null && flags and 0x01 != 0) throw PrinterException("out of paper or the lid is open")
                val profile = _saved.value?.profile ?: PrinterProfile.CTP500
                val job = withContext(Dispatchers.Default) { CatProtocol.buildJob(rows, height, profile) }
                val mark = l.stateMark()
                l.write(job, flow = true)
                if (profile == PrinterProfile.P1) {
                    // The job ends A1, A8, A3: the A3 is answered when the printer gets there.
                    val done = l.awaitState(mark, 8_000L + (height + CatProtocol.P1_FEED_DOTS) * 25L)
                        ?: throw PrinterException("the printer did not say it had printed")
                    if (done and 0x01 != 0) throw PrinterException("out of paper or the lid is open")
                }
            }
            PrinterDialect.ESCPOS -> {
                val profile = _saved.value?.profile ?: PrinterProfile.CTP500
                val job = withContext(Dispatchers.Default) { RasterJobs.buildJob(rows, height, profile) }
                l.write(job, flow = false)
            }
        }
        _status.value = PrinterStatus(PrinterStatus.Phase.CONNECTED)
        scheduleClose()
    }

    /** Prints a saved fax. Marks it unprinted when it fails, and printed when it works. */
    suspend fun print(fax: SavedFax): Boolean {
        if (_saved.value == null) return false
        val machine = Machine.get(app)
        val ok = jobs.withLock {
            try {
                val (rows, height) = withContext(Dispatchers.Default) { rowsOf(machine.store.imageFile(fax).path) }
                send(rows, height)
                logInfo(Tag.PRINTER, "Printed ${fax.id}, $height rows")
                true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                fail(e)
                false
            }
        }
        machine.store.setUnprinted(fax.id, !ok)
        machine.reload()
        return ok
    }

    /** Prints every fax waiting for the printer, oldest first, stopping at the first that fails. */
    suspend fun printUnprinted() {
        val machine = Machine.get(app)
        machine.reload()
        for (fax in machine.faxes.value.filter { it.unprinted }.sortedBy { it.receivedAt }) {
            if (!print(fax)) return
        }
    }

    /**
     * Called with a fax just received and saved. With [now] false (a poll in
     * the background) it is only marked to print; the caller prints it.
     */
    suspend fun received(fax: SavedFax, now: Boolean = true) {
        if (_saved.value == null) return
        try {
            Machine.get(app).store.setUnprinted(fax.id, true)
            if (now) print(fax)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.PRINTER, "Could not print ${fax.id}: ${e.message}")
        }
    }

    fun printLater(fax: SavedFax) {
        scope.launch { print(fax) }
    }

    suspend fun printTestSheet(): Boolean = jobs.withLock {
        try {
            val p = _saved.value ?: return@withLock false
            val (rows, height) = withContext(Dispatchers.Default) {
                val sheet = testSheet(Machine.get(app).config.value?.name, p)
                val pixels = IntArray(sheet.width * sheet.height)
                sheet.getPixels(pixels, 0, sheet.width, 0, 0, sheet.width, sheet.height)
                PrinterRaster.pack(pixels, sheet.width, sheet.height) to sheet.height
            }
            send(rows, height)
            true
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            fail(e)
            false
        }
    }

    private fun rowsOf(path: String): Pair<ByteArray, Int> {
        val decoded = BitmapFactory.decodeFile(path) ?: throw PrinterException("the fax's picture is missing")
        val bitmap = if (decoded.width == PrinterRaster.WIDTH) decoded else {
            val h = maxOf(1, decoded.height * PrinterRaster.WIDTH / decoded.width)
            Bitmap.createScaledBitmap(decoded, PrinterRaster.WIDTH, h, false)
        }
        val pixels = IntArray(bitmap.width * bitmap.height)
        bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
        return PrinterRaster.pack(pixels, bitmap.width, bitmap.height) to bitmap.height
    }

    /** A test sheet: what the printer is and how it is reached, and solid, striped and fine patterns. */
    private fun testSheet(machine: String?, p: SavedPrinter): Bitmap {
        val w = PrinterRaster.WIDTH
        val h = 300
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.drawColor(Color.WHITE)
        val ink = Paint().apply { color = Color.BLACK; isAntiAlias = false }
        val big = Paint(ink).apply { typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD); textSize = 40f }
        val small = Paint(ink).apply { typeface = Typeface.MONOSPACE; textSize = 20f }
        c.drawText("FACSIMILE", 8f, 44f, big)
        c.drawText("TEST SHEET", 8f, 74f, small)
        machine?.takeIf { it.isNotBlank() }?.let { c.drawText(it.uppercase().take(30), 8f, 100f, small) }
        c.drawText(p.name.uppercase().take(30), 8f, 126f, small)
        c.drawText("${p.profile.label}, ${p.transport.label}, ${(p.dialect ?: PrinterDialect.CAT).label}", 8f, 152f, small)
        c.drawText(SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.US).format(Date()), 8f, 178f, small)
        c.drawRect(0f, 196f, w.toFloat(), 220f, ink)
        for (x in 0 until w step 16) c.drawRect(x.toFloat(), 228f, x + 8f, 252f, ink)
        for (y in 260 until 292) for (x in 0 until w) if ((x + y) % 2 == 0) bmp.setPixel(x, y, Color.BLACK)
        return bmp
    }

    companion object {
        private const val IDLE_CLOSE_MS = 30_000L

        val PERMISSIONS = arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        val SERVICE_UUIDS = (BleLink.SERVICES + BleLink.ESC_POS.map { it.first }).map { ParcelUuid(it) }.toSet()

        @Volatile private var instance: Printer? = null

        fun get(context: Context): Printer = instance ?: synchronized(this) {
            instance ?: Printer(context.applicationContext).also { instance = it }
        }
    }
}
