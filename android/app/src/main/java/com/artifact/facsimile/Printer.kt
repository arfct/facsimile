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
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.ParcelUuid
import android.os.SystemClock
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.net.Inet4Address
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

enum class PrinterTransport(val label: String) {
    LE("LOW ENERGY"), CLASSIC("CLASSIC"),
    /** Raw ESC/POS on TCP (9100): the address is `host:port`. docs/plans/2026-12-13-network-printers.md. */
    NETWORK("NETWORK");

    val isBluetooth: Boolean get() = this != NETWORK
}

enum class PrinterDialect(val label: String) { CAT("CAT"), ESCPOS("ESC/POS") }

/** A printer added on this phone. */
data class SavedPrinter(
    val address: String,
    val name: String,
    val transport: PrinterTransport,
    val dialect: PrinterDialect? = null,
    /** ESC/POS taken from silence: asked again on the next connection. */
    val guessed: Boolean = false,
    /** The model, by its name: see [PrinterProfile.forName]. */
    val profile: PrinterProfile = PrinterProfile.forName(name),
    /** Prints received faxes. Off: kept, but nothing is queued for it. */
    val enabled: Boolean = true,
    /** Sends the image stored before printing (GS ( L bands, GS 8 L blocks on the TM-m30III), where the model takes it; off falls back to GS v 0. */
    val storeBands: Boolean = profile.storesBandsByDefault,
    /** Prints the fax rotated 180°, so its bottom comes out first. On for the M02 family, the NT-861 and the TM-m30III. */
    val rotate: Boolean = profile.rotatesByDefault,
    /** A receipt printer cuts the paper after each fax. */
    val cut: Boolean = true,
    /** A receipt printer beeps after each fax. */
    val beep: Boolean = false,
    /**
     * STORE THEN PRINT was set by hand ([Printer.setStoreBands]): it is kept when the model
     * changes. Not set, [storeBands] follows the model's default. See [PrinterBook.decode].
     */
    val storeBandsSet: Boolean = false,
) {
    /**
     * The name shown. A network printer: its model's maker and model ([PrinterProfile.makerModel]),
     * which its `GS I` answer gave; its saved name (`TM-M30III`) is not a Bluetooth name, and read
     * as one it would show as the NETUM. A Bluetooth printer: maker and model when the advertised
     * name gives them (`TM-m30III` shows as NETUM NT-861, `TM-m30III_xxxxxx` as EPSON TM-M30III),
     * unless it was saved as another known model. Same as iOS's `PrinterChoice.displayName`.
     */
    val displayName: String get() = when {
        transport == PrinterTransport.NETWORK -> profile.makerModel ?: name
        PrinterProfile.forName(name) != profile && profile.makerModel != null -> profile.makerModel!!
        else -> PrinterProfile.modelName(name) ?: name
    }

    /**
     * The dots a row its jobs take: the model's width, 384 for one that speaks the cat dialect.
     * A fax is drawn this wide to print on it ([PrintWidth]). The same rule as iOS.
     */
    val printDots: Int get() = if (dialect == PrinterDialect.CAT) PrinterRaster.WIDTH else profile.dots
}

/**
 * Names cat printers advertise: "printer" covers the CTP500's "Stone Printer", "Mini Printer"
 * and the like (the list in CTP500-Print-Server's printers.py), plus CTP, CorePrint, YHK, AiPrint
 * (`AiPrint-####`, NEWISION's sticker printer, which speaks the cat protocol) and P1-.
 */
internal fun looksLikePrinter(name: String?): Boolean {
    if (name.isNullOrBlank()) return false
    val n = name.lowercase()
    return listOf("printer", "ctp", "coreprint", "core print", "yhk", "aiprint").any { it in n } ||
        PrinterProfile.forName(name) != PrinterProfile.CTP500
}

/**
 * How a device the scan found ranks in ADD MACHINE's list, and the model it is added as. The iOS
 * app's `PrinterMatch` is the same rule.
 */
data class PrinterMatch(val rank: Rank, val profile: PrinterProfile) {
    enum class Rank {
        /** Its name is a model the app knows: P1, M02 family, NT-861, CTP500. */
        MODEL,
        /** It advertises a printer service the app speaks. */
        SERVICE,
        /** It has a printer's name, and no known model or service. */
        NAME,
        /** Anything else, listed under OTHER DEVICES. */
        OTHER,
    }

    val likely: Boolean get() = rank != Rank.OTHER

    /** Under the name in the list: the model, or for a likely printer of no known model, the model it prints as. */
    val caption: String? get() = when (rank) {
        Rank.MODEL -> profile.label
        Rank.SERVICE, Rank.NAME -> "PRINTS AS ${profile.label}"
        Rank.OTHER -> null
    }

    companion object {
        val OTHER = PrinterMatch(Rank.OTHER, PrinterProfile.CTP500)

        /** Names a CTP500 advertises: its model, and `Stone Printer` (docs/plans/2026-12-12-receipt-printers.md). */
        private val CTP500_NAMES = listOf("CTP500", "STONE PRINTER")

        fun of(name: String?, advertisesService: Boolean): PrinterMatch {
            val profile = PrinterProfile.forName(name)
            val n = name.orEmpty().uppercase().replace("-", "")
            return when {
                profile != PrinterProfile.CTP500 || CTP500_NAMES.any { it in n } -> PrinterMatch(Rank.MODEL, profile)
                advertisesService -> PrinterMatch(Rank.SERVICE, profile)
                looksLikePrinter(name) -> PrinterMatch(Rank.NAME, profile)
                else -> OTHER
            }
        }

        /** Known models first, then printer services, then printer names, then everything else; by name within each. */
        val ORDER: Comparator<FoundDevice> = compareBy<FoundDevice> { it.match.rank }.thenBy { it.name.lowercase() }
    }
}

/** A device the scan found, and how likely a printer it is. */
data class FoundDevice(val address: String, val name: String, val transport: PrinterTransport, val match: PrinterMatch) {
    /** Advertises a printer's service or has a printer's name. */
    val likely: Boolean get() = match.likely
}

/** A printer as PRINT TO lists it. */
data class PrintChoice(val address: String, val name: String, val detail: String) {
    companion object {
        /** How the printer is, and a network printer's address, which tells two of one model apart. */
        fun detail(p: SavedPrinter, status: PrinterStatus, on: Boolean): String {
            val text = when {
                !on -> "OFF"
                status.phase == PrinterStatus.Phase.FAILED -> "NOT CONNECTED"
                else -> status.label
            }
            return if (p.transport == PrinterTransport.NETWORK) "$text, ${p.address}" else text
        }
    }
}

data class PrinterStatus(val phase: Phase = Phase.IDLE, val message: String? = null) {
    enum class Phase { IDLE, CONNECTING, CONNECTED, PRINTING, FAILED, ONLINE, OFFLINE, NO_STATUS }

    val label: String get() = when (phase) {
        Phase.IDLE -> "NOT CONNECTED"
        Phase.CONNECTING -> "CONNECTING"
        Phase.CONNECTED -> "CONNECTED"
        Phase.PRINTING -> "PRINTING"
        Phase.FAILED -> "NOT PRINTING: ${message.orEmpty().uppercase()}"
        Phase.ONLINE -> "ONLINE"
        Phase.OFFLINE -> "OFFLINE"
        Phase.NO_STATUS -> "NO STATUS"
    }
}

/**
 * Prints received faxes on the receipt printers added on this phone: the cat dialect over
 * Bluetooth Low Energy, or either dialect over Classic RFCOMM, as
 * docs/plans/2026-12-12-receipt-printers.md lays out. Each printer that is on gets each fax
 * received, in its own queue, over its own link and under its own lock, so one that fails or is
 * out of range leaves the others printing (docs/plans/2026-12-13-fast-multi-printer.md). A fax a
 * printer has not printed waits in its queue and prints, oldest first, when it next connects.
 */
@SuppressLint("MissingPermission")
class Printer private constructor(private val app: Context) {
    private val prefs = app.getSharedPreferences("printers", Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    /** One printer's connection: its lock, link and idle timer. */
    private class Conn {
        val jobs = Mutex()
        var link: PrinterLink? = null
        var idleClose: Job? = null
        /** The last ESC/POS job was cut short: the next starts with [RasterJobs.FINISH_CUT_SHORT]. */
        var cutShort = false
    }

    private val units = mutableMapOf<String, Conn>()
    private fun unit(address: String): Conn = synchronized(units) { units.getOrPut(address.uppercase()) { Conn() } }

    private val _printers = MutableStateFlow<List<SavedPrinter>>(emptyList())
    /** Every printer added, in the order added. */
    val printers: StateFlow<List<SavedPrinter>> = _printers.asStateFlow()

    private val _default = MutableStateFlow<String?>(null)
    /**
     * The default machine: null for ON SCREEN, or a printer's address. It gets every fax; a
     * printer that is the default is always on. docs/plans/2026-12-13-fast-multi-printer.md, "Machines".
     */
    val defaultMachine: StateFlow<String?> = _default.asStateFlow()

    fun isDefault(address: String): Boolean = _default.value?.let { BackgroundPrinting.sameAddress(it, address) } == true

    private val queueLock = Any()

    private val _statuses = MutableStateFlow<Map<String, PrinterStatus>>(emptyMap())
    /** Each printer's status, by upper-case address. */
    val statuses: StateFlow<Map<String, PrinterStatus>> = _statuses.asStateFlow()

    fun status(address: String): PrinterStatus = _statuses.value[address.uppercase()] ?: PrinterStatus()
    private fun setStatus(address: String, s: PrinterStatus) {
        _statuses.value = _statuses.value + (address.uppercase() to s)
    }

    private val _found = MutableStateFlow<List<FoundDevice>>(emptyList())
    val found: StateFlow<List<FoundDevice>> = _found.asStateFlow()

    private val _scanning = MutableStateFlow(false)
    val scanning: StateFlow<Boolean> = _scanning.asStateFlow()

    private val _netFound = MutableStateFlow<List<NetPrinter.Probe>>(emptyList())
    /** Printers the network search found, by address. */
    val netFound: StateFlow<List<NetPrinter.Probe>> = _netFound.asStateFlow()

    private val _netSearching = MutableStateFlow(false)
    val netSearching: StateFlow<Boolean> = _netSearching.asStateFlow()
    private var netSearch: Job? = null

    /** Some printer is added. */
    val isAttached: Boolean get() = _printers.value.isNotEmpty()

    /** Some printer is added and on. */
    val hasEnabled: Boolean get() = _printers.value.any { it.enabled }

    private val _jobs = MutableStateFlow(PrintJobs())
    /** Every fax's print job: one a fax, not one a printer. docs/plans/2026-12-19-print-once-nearest.md. */
    val jobs: StateFlow<PrintJobs> = _jobs.asStateFlow()

    /** One pass over what waits at a time. */
    private val drainLock = Mutex()

    /** Faxes still to print. */
    val waitingCount: Int get() = _jobs.value.open.size

    /** Every fax still to print. */
    fun waitingIds(): Set<String> = _jobs.value.open

    /** How many faxes [address] may yet print: on it, held for it, or waiting for the nearest. */
    fun waitingFor(address: String): Int = _jobs.value.count(address)

    private val adapter: BluetoothAdapter?
        get() = (app.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

    val hasBluetooth: Boolean get() = adapter != null
    val isBluetoothOn: Boolean get() = runCatching { adapter?.isEnabled == true }.getOrDefault(false)

    fun hasPermission(): Boolean = PERMISSIONS.all { app.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    /** Bluetooth printers can be reached now: allowed and on. Network printers need neither. */
    private val bluetoothReady: Boolean get() = hasPermission() && isBluetoothOn

    /** [p] can be reached now, as far as the phone knows. */
    private fun reachable(p: SavedPrinter): Boolean = !p.transport.isBluetooth || bluetoothReady

    /** Some printer that is on can be reached from the background: a network printer, or Bluetooth allowed and on. */
    val canPrintNow: Boolean get() = _printers.value.any { it.enabled && reachable(it) }

    init {
        load()
    }

    // Saving

    private fun load() {
        if (prefs.contains("list")) {
            _printers.value = PrinterBook.decode(prefs.getString("list", null))
            loadDefault()
            loadJobs()
            return
        }
        // From one printer per phone: the saved printer is the list; faxes marked unprinted wait for it.
        val old = app.getSharedPreferences("printer", Context.MODE_PRIVATE)
        val legacy = old.getString("address", null)?.let { address ->
            val name = old.getString("name", null) ?: address
            val profile = old.getString("profile", null)?.let { runCatching { PrinterProfile.valueOf(it) }.getOrNull() } ?: PrinterProfile.forName(name)
            SavedPrinter(
                address = address,
                name = name,
                transport = runCatching { PrinterTransport.valueOf(old.getString("transport", "") ?: "") }.getOrDefault(PrinterTransport.LE),
                dialect = old.getString("dialect", null)?.let { runCatching { PrinterDialect.valueOf(it) }.getOrNull() },
                guessed = old.getBoolean("guessed", false),
                profile = profile,
            )
        }
        val unprinted = if (legacy == null) emptyList() else runCatching {
            FaxStore(java.io.File(app.filesDir, "facsimile")).listFaxes().filter { it.unprinted }.sortedBy { it.receivedAt }.map { it.id }
        }.getOrDefault(emptyList())
        val (list, q) = PrinterBook.migrate(legacy, unprinted)
        _printers.value = list
        _jobs.value = PrintJobs.migrate(q, list)
        persist()
        loadDefault()
        old.edit().clear().apply()
        if (legacy != null) logInfo(Tag.PRINTER, "Moved ${legacy.name} into the printer list, ${unprinted.size} waiting")
    }

    /**
     * The jobs as saved, or made from the queues each printer had before. A job left printing
     * was cut off with the app: it waits for its printer.
     */
    private fun loadJobs() {
        val saved = prefs.getString("jobs", null)
        val loaded = if (saved != null) PrintJobs.decode(saved)
        else PrintJobs.migrate(PrintQueues.decode(prefs.getString("queues", null)), _printers.value)
        _jobs.value = loaded.recovered().released(PrinterBook.receivers(_printers.value, _default.value).map { it.address })
        prefs.edit().putString("jobs", _jobs.value.encode()).remove("queues").apply()
    }

    /** The default as stored; the first time, the first printer that is on, or ON SCREEN. */
    private fun loadDefault() {
        val stored = prefs.getString("default", null)
        val d = PrinterBook.defaultOf(stored, _printers.value)
        _default.value = d
        if (stored == null || PrinterBook.encodeDefault(d) != stored) {
            prefs.edit().putString("default", PrinterBook.encodeDefault(d)).apply()
            if (stored == null) logInfo(Tag.PRINTER, "Default machine: ${d?.let { printer(it)?.name } ?: "ON SCREEN"}")
        }
        // A printer that is the default is on.
        if (d != null && printer(d)?.enabled == false) savePrinters(PrinterBook.makeDefault(_printers.value, d))
    }

    /** Makes [address] the default machine, or ON SCREEN with null. A printer made the default turns on. */
    fun setDefault(address: String?) {
        val p = address?.let(::printer)
        if (address != null && p == null) return
        val d = p?.address
        if (d != null && !p.enabled) setEnabled(d, true)
        _default.value = d
        prefs.edit().putString("default", PrinterBook.encodeDefault(d)).apply()
        logInfo(Tag.PRINTER, "Default machine: ${p?.name ?: "ON SCREEN"}")
    }

    private fun persist() {
        prefs.edit().putString("list", PrinterBook.encode(_printers.value)).putString("jobs", _jobs.value.encode()).apply()
    }

    private fun savePrinters(list: List<SavedPrinter>) {
        _printers.value = list
        persist()
    }

    private fun update(address: String, change: (SavedPrinter) -> SavedPrinter) {
        savePrinters(_printers.value.map { if (BackgroundPrinting.sameAddress(it.address, address)) change(it) else it })
    }

    fun printer(address: String): SavedPrinter? = _printers.value.firstOrNull { BackgroundPrinting.sameAddress(it.address, address) }

    private fun changeJobs(change: (PrintJobs) -> PrintJobs) {
        val before: PrintJobs
        synchronized(queueLock) {
            before = _jobs.value
            _jobs.value = change(_jobs.value)
            persist()
        }
        // Printed or unconfirmed: PRINTED for the sender (viewed-printed plan, decision 2).
        Machine.get(app).jobsChanged(before, _jobs.value)
        // The print notification follows the jobs (live-activities plan, decision 2).
        FaxProgressNotifications.syncPrints(app, _jobs.value, Machine.get(app).faxes.value)
    }

    /** With a printer turned off or removed: what was held for it is free; with none left, nothing waits. */
    private fun releaseJobs() {
        val before = _jobs.value.open
        changeJobs { it.released(PrinterBook.receivers(_printers.value, _default.value).map { p -> p.address }) }
        syncUnprinted(before)
    }

    /** Marks each of [ids] unprinted while it is still to print, for the notification and the widget. */
    private fun syncUnprinted(ids: Collection<String>) {
        if (ids.isEmpty()) return
        val machine = Machine.get(app)
        val open = _jobs.value.open
        for (id in ids.toSet()) machine.store.setUnprinted(id, id in open)
        machine.reload()
        // A print may have left the faxes an INCOMING FAX notification named all printed.
        FaxNotifications.refresh(app)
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
            val match = PrinterMatch.of(name, uuids.any { it in SERVICE_UUIDS })
            if (name.isNullOrBlank() && !match.likely) return
            remember(FoundDevice(r.device.address, name ?: r.device.address, PrinterTransport.LE, match))
        }
    }

    private fun remember(d: FoundDevice) {
        val list = _found.value
        if (list.any { it.address == d.address && it.transport == d.transport }) return
        _found.value = (list + d).sortedWith(PrinterMatch.ORDER)
    }

    /**
     * Debug builds: ADD MACHINE's NEARBY list, made up. Each name, `+` first when it advertises a
     * printer service; `net:HOST` is a network printer that answered the probe, an NT-861.
     */
    fun debugFound(names: List<String>) {
        val (net, ble) = names.partition { it.startsWith("net:") }
        _found.value = ble.mapIndexed { i, n ->
            val service = n.startsWith("+")
            val name = n.removePrefix("+")
            FoundDevice("00:00:00:00:00:%02X".format(i), name, PrinterTransport.LE, PrinterMatch.of(name, service))
        }.sortedWith(PrinterMatch.ORDER)
        _netFound.value = net.map { NetPrinter.Probe(it.removePrefix("net:"), NetPrinter.PORT, NetPrinter.Status.ONLINE, "NETUM", "NT-861") }
        debugNearby = true
    }

    /** Debug builds: the NEARBY lists are made up, so nothing scans over them. */
    @Volatile var debugNearby = false
        private set

    private var scanJob: Job? = null

    fun startScan() {
        val a = adapter ?: return
        if (!hasPermission() || !isBluetoothOn) return
        stopScan()
        _found.value = emptyList()
        runCatching {
            a.bondedDevices.orEmpty().forEach { d ->
                val name = runCatching { d.name }.getOrNull() ?: d.address
                val match = PrinterMatch.of(name, false)
                if (d.type == BluetoothDevice.DEVICE_TYPE_CLASSIC || d.type == BluetoothDevice.DEVICE_TYPE_DUAL) {
                    remember(FoundDevice(d.address, name, PrinterTransport.CLASSIC, match))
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

    // Adding, connecting, removing

    /**
     * Adds [device] to the printers, and unless [connect] is false (the Printer page associates
     * it as a companion device first, while it still advertises), connects and finds out which
     * dialect it speaks. Returns the printer as saved.
     */
    fun add(device: FoundDevice, connect: Boolean = true): SavedPrinter {
        stopScan()
        val p = SavedPrinter(device.address, device.name, device.transport)
        savePrinters(PrinterBook.add(_printers.value, p))
        logInfo(Tag.PRINTER, "Added ${p.name} (${p.profile.label}); ${_printers.value.size} printers")
        if (connect) scope.launch { connect(p.address) }
        return printer(p.address) ?: p
    }

    /** This phone's IPv4 address on Wi-Fi (or Ethernet), for the network search; null when it has none. */
    fun localIpv4(): String? {
        val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return null
        val networks = listOfNotNull(cm.activeNetwork) + cm.allNetworks.toList()
        for (n in networks.distinct()) {
            val caps = cm.getNetworkCapabilities(n) ?: continue
            if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) && !caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) continue
            val v4 = cm.getLinkProperties(n)?.linkAddresses?.map { it.address }?.firstOrNull { it is Inet4Address && !it.isLoopbackAddress }
            if (v4 != null) return v4.hostAddress
        }
        return null
    }

    /**
     * Tries TCP 9100 on every other address of this phone's /24, [NetPrinter.SEARCH_PARALLEL] at a
     * time, and asks each that answers what it is. False when the phone is on no Wi-Fi.
     */
    /** [only] (debug builds): just those hosts, on [port]. */
    fun searchNetwork(only: List<String>? = null, port: Int = NetPrinter.PORT): Boolean {
        if (!LocalNetwork.isGranted(app)) logError(Tag.PRINTER, "Network search without local network access: nothing will answer")
        val hosts = only ?: NetPrinter.subnetHosts(localIpv4() ?: return false)
        if (hosts.isEmpty()) return false
        netSearch?.cancel()
        _netFound.value = emptyList()
        _netSearching.value = true
        logInfo(Tag.PRINTER, "Searching ${hosts.size} addresses for printers on $port")
        netSearch = scope.launch {
            try {
                val found = NetPrinter.search(hosts, port) { p ->
                    _netFound.value = (_netFound.value.filterNot { it.address == p.address } + p).sortedBy { NetPrinter.sortKey(it.host) }
                }
                logInfo(Tag.PRINTER, "Network search: ${found.size} found")
            } finally {
                _netSearching.value = false
            }
        }
        return true
    }

    fun stopNetworkSearch() {
        netSearch?.cancel()
        _netSearching.value = false
    }

    /**
     * Asks the printer at [text] (`host` or `host:port`) what it is; null when nothing takes the
     * connection. A probe that does not [NetPrinter.Probe.answers] is not a receipt printer.
     */
    suspend fun probe(text: String): NetPrinter.Probe? {
        val (host, port) = NetPrinter.parseAddress(text) ?: return null
        return NetPrinter.probe(host, port)
    }

    /**
     * Adds a network printer at [address] (`host:port`) as [profile], ESC/POS, then checks it and
     * prints what waits. Returns the printer as saved.
     */
    fun addNetwork(address: String, profile: PrinterProfile, name: String = NetPrinter.nameFor(profile)): SavedPrinter {
        stopScan()
        val p = SavedPrinter(address, name, PrinterTransport.NETWORK, PrinterDialect.ESCPOS, profile = profile)
        savePrinters(PrinterBook.add(_printers.value, p))
        logInfo(Tag.PRINTER, "Added ${p.name} (${p.profile.label}) at $address; ${_printers.value.size} printers")
        scope.launch { connect(p.address) }
        return printer(p.address) ?: p
    }

    /**
     * Moves the network printer at [old] to [text] (`host` or `host:port`): its queue, the
     * default and its switches follow. Returns the new address, or null when [text] is not one
     * or another printer has it.
     */
    fun setAddress(old: String, text: String): String? {
        val p = printer(old) ?: return null
        if (p.transport != PrinterTransport.NETWORK) return null
        val (host, port) = NetPrinter.parseAddress(text) ?: return null
        val new = NetPrinter.formatAddress(host, port)
        if (BackgroundPrinting.sameAddress(new, old)) return old
        if (printer(new) != null) return null
        val wasDefault = isDefault(old)
        savePrinters(PrinterBook.readdress(_printers.value, old, new))
        changeJobs { it.readdress(old, new) }
        if (wasDefault) setDefault(new)
        _statuses.value = _statuses.value - old.uppercase()
        logInfo(Tag.PRINTER, "Moved ${p.name} from $old to $new")
        scope.launch { connect(new) }
        return new
    }

    /** Removes the printer at [address]: its link, its queue and its background printing go. */
    fun remove(address: String) {
        stopScan()
        scope.launch {
            val u = unit(address)
            u.jobs.withLock { disconnect(address, u) }
            if (isDefault(address)) setDefault(null)
            savePrinters(PrinterBook.remove(_printers.value, address))
            _statuses.value = _statuses.value - address.uppercase()
            PrinterCompanion.get(app).forget(address)
            releaseJobs()
            logInfo(Tag.PRINTER, "Removed $address; ${_printers.value.size} printers")
        }
    }

    /** Turns the printer at [address] on or off. Off frees what was held for it and lets go of it. */
    fun setEnabled(address: String, on: Boolean) {
        // The default prints every fax: make another machine the default first.
        if (!on && isDefault(address)) return
        update(address) { it.copy(enabled = on) }
        if (on) return
        releaseJobs()
        release(address)
    }

    fun setStoreBands(address: String, on: Boolean) = update(address) { it.copy(storeBands = on, storeBandsSet = true) }

    fun setRotate(address: String, on: Boolean) = update(address) { it.copy(rotate = on) }

    fun setCut(address: String, on: Boolean) = update(address) { it.copy(cut = on) }

    fun setBeep(address: String, on: Boolean) = update(address) { it.copy(beep = on) }

    /**
     * Connects to [address], then prints what waits, each fax on the nearest printer. With [pollFirst] and
     * the app's long poll not running, polls the server once before printing (decision 11 of
     * docs/plans/2026-12-14-push.md), so a fax still there prints with the rest.
     */
    suspend fun connect(address: String, pollFirst: Boolean = true): Boolean {
        val saved = printer(address) ?: return false
        val u = unit(address)
        val ok = if (saved.transport == PrinterTransport.NETWORK) u.jobs.withLock { check(address) } else u.jobs.withLock {
            try {
                ensureLink(address, u)
                setStatus(address, PrinterStatus(PrinterStatus.Phase.CONNECTED))
                scheduleClose(address, u)
                true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                fail(address, u, e)
                false
            }
        }
        if (ok && pollFirst) pollBeforePrint()
        // Whether or not this one answered: what waits goes to the nearest that does.
        printPasses()
        return ok
    }

    /** One poll of the server, without the long wait, when the app's long poll is not running. Never throws but for cancellation. */
    private suspend fun pollBeforePrint() {
        val machine = Machine.get(app)
        if (!BackgroundPrinting.shouldPollBeforePrint(!machine.needsSetup, machine.isPolling)) return
        try {
            machine.catchUp()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.MACHINE, "Poll before printing failed: ${e.message}")
        }
    }

    /**
     * Asks the network printer at [address] its status on a connection of its own, closed after.
     * True when it is there and not offline. Call holding its unit's lock.
     */
    private suspend fun check(address: String): Boolean {
        val (host, port) = NetPrinter.parseAddress(address) ?: return false
        if (!LocalNetwork.isGranted(app) && !LocalNetwork.isLoopback(host)) {
            setStatus(address, PrinterStatus(PrinterStatus.Phase.FAILED, NO_LOCAL_NETWORK))
            logError(Tag.PRINTER, "No local network access for $address")
            return false
        }
        setStatus(address, PrinterStatus(PrinterStatus.Phase.CONNECTING))
        val probe = NetPrinter.probe(host, port)
        if (probe != null && !probe.answers) {
            setStatus(address, PrinterStatus(PrinterStatus.Phase.FAILED, "not a receipt printer"))
            logError(Tag.PRINTER, "Network printer $address " + (probe.standard?.let { "is a standard printer over IPP ($it)" } ?: "answered nothing") + ": not a receipt printer")
            return false
        }
        val phase = when (probe?.status) {
            null -> {
                setStatus(address, PrinterStatus(PrinterStatus.Phase.FAILED, "no printer at $address"))
                logError(Tag.PRINTER, "No printer at $address")
                return false
            }
            NetPrinter.Status.ONLINE -> PrinterStatus.Phase.ONLINE
            NetPrinter.Status.OFFLINE -> PrinterStatus.Phase.OFFLINE
            NetPrinter.Status.NONE -> PrinterStatus.Phase.NO_STATUS
        }
        setStatus(address, PrinterStatus(phase))
        logInfo(Tag.PRINTER, "Network printer $address: ${phase.name}, ${probe.maker ?: "-"} ${probe.model ?: "-"}")
        reidentify(address, probe.maker, probe.model)
        return phase != PrinterStatus.Phase.OFFLINE
    }

    /**
     * A network printer whose `GS I` answer names another model than it was saved as (an older
     * build saved a network TM-m30III as the NT-861) takes that model and its name: see
     * [PrinterBook.reidentify]. Asked on connect, never per job.
     */
    private fun reidentify(address: String, maker: String?, model: String?) {
        val saved = printer(address) ?: return
        val next = PrinterBook.reidentify(saved, maker, model) ?: return
        update(address) { PrinterBook.reidentify(it, maker, model) ?: it }
        logInfo(Tag.PRINTER, "Network printer $address answered ${maker ?: "-"} ${model ?: "-"}: was ${saved.profile.label} (${saved.name}), now ${next.profile.label} (${next.name}); STORE THEN PRINT ${if (next.storeBands) "on" else "off"}")
    }

    /** Asks the network printer at [address] its status, outside any screen's lifetime. */
    fun checkLater(address: String) {
        scope.launch { unit(address).let { u -> u.jobs.withLock { check(address) } } }
    }

    /**
     * Prints what waits, each fax once on the nearest printer that can be reached, from a
     * service or a worker with no activity running. With [close] lets go of each printer
     * after, so it advertises again. With [pollFirst], polls the server once first, as [connect]
     * does; a caller that has just polled passes false. Returns true when nothing is left waiting.
     */
    suspend fun printWaiting(close: Boolean, pollFirst: Boolean = true): Boolean {
        if (pollFirst) pollBeforePrint()
        try {
            printPasses()
        } finally {
            if (close) withContext(NonCancellable) {
                for (p in _printers.value) unit(p.address).let { u -> if (u.link != null) u.jobs.withLock { disconnect(p.address, u) } }
            }
        }
        return waitingCount == 0
    }

    /** Lets go of every printer, once any print running is done. */
    fun release() {
        for (p in _printers.value) release(p.address)
    }

    fun release(address: String) {
        scope.launch { unit(address).let { u -> u.jobs.withLock { disconnect(address, u) } } }
    }

    /** Connects to [address], outside any screen's lifetime. */
    fun connectLater(address: String) {
        scope.launch { connect(address) }
    }

    /** On opening the app: prints what waits, on the nearest printer that can be reached. */
    fun connectIfWaiting() {
        if (_jobs.value.waitingCount == 0 || candidates(emptySet()).isEmpty()) return
        scope.launch {
            pollBeforePrint()
            printPasses()
        }
    }

    private fun disconnect(address: String, u: Conn) {
        u.idleClose?.cancel()
        u.link?.close()
        u.link = null
        if (status(address).phase != PrinterStatus.Phase.FAILED) setStatus(address, PrinterStatus())
    }

    private fun fail(address: String, u: Conn, e: Exception) {
        val message = (e as? PrinterException)?.message ?: e.message ?: e.javaClass.simpleName
        logError(Tag.PRINTER, "Failed on ${printer(address)?.name ?: address}: $message")
        u.link?.close()
        u.link = null
        setStatus(address, PrinterStatus(PrinterStatus.Phase.FAILED, message))
    }

    /** The open link, opening it (and detecting the dialect) if need be. Call holding the unit's lock. */
    private suspend fun ensureLink(address: String, u: Conn): Pair<PrinterLink, PrinterDialect> {
        val p = printer(address) ?: throw PrinterException("no printer")
        val current = u.link
        if (current != null && p.dialect != null) return current to p.dialect
        if (p.transport == PrinterTransport.NETWORK) throw PrinterException("a network printer has no standing link")
        val a = adapter ?: throw PrinterException("this phone has no Bluetooth")
        if (!hasPermission()) throw PrinterException("Bluetooth is not allowed")
        if (!isBluetoothOn) throw PrinterException("Bluetooth is off")
        setStatus(address, PrinterStatus(PrinterStatus.Phase.CONNECTING))
        val device = a.getRemoteDevice(p.address)
        val l = when (p.transport) {
            PrinterTransport.LE -> BleLink(app, device)
            PrinterTransport.CLASSIC -> RfcommLink(a, device)
            PrinterTransport.NETWORK -> throw PrinterException("not Bluetooth")
        }
        l.profile = p.profile
        l.open()
        u.link = l
        val dialect = when {
            // Phomemos and the NT-861 speak only ESC/POS: never asked in the cat dialect.
            p.profile.escPosOnly || (l is BleLink && l.isEscPos) -> PrinterDialect.ESCPOS
            p.transport == PrinterTransport.LE && !(l is BleLink && l.isUart) -> PrinterDialect.CAT
            p.dialect == PrinterDialect.CAT && !p.guessed -> PrinterDialect.CAT
            else -> detect(l)
        }
        val guessed = p.transport == PrinterTransport.CLASSIC && dialect == PrinterDialect.ESCPOS && !p.profile.escPosOnly
        if (dialect != p.dialect || guessed != p.guessed) update(address) { it.copy(dialect = dialect, guessed = guessed) }
        (l as? BleLink)?.readRssi()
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

    private fun scheduleClose(address: String, u: Conn) {
        u.idleClose?.cancel()
        u.idleClose = scope.launch {
            delay(IDLE_CLOSE_MS)
            u.jobs.withLock { disconnect(address, u) }
        }
    }

    // Printing

    /** Prints packed rows on [address]. Throws on failure. Call holding its unit's lock. */
    /** [rows] are [width] dots wide: 384, or the printer's own width when drawn at it ([PrintWidth]). */
    private suspend fun send(address: String, u: Conn, rows: ByteArray, height: Int, width: Int = PrinterRaster.WIDTH, progress: (PrintSent) -> Unit = {}) {
        u.idleClose?.cancel()
        printer(address)?.takeIf { it.transport == PrinterTransport.NETWORK }?.let { return sendNetwork(address, u, it, rows, height, width, progress) }
        val (l, dialect) = ensureLink(address, u)
        val p = printer(address) ?: throw PrinterException("no printer")
        setStatus(address, PrinterStatus(PrinterStatus.Phase.PRINTING))
        val profile = p.profile
        val started: Long
        val job: ByteArray
        val encoding: RasterJobs.Encoding
        when (dialect) {
            PrinterDialect.CAT -> {
                // Out of paper or an open lid would swallow the job without a word.
                val flags = CatProtocol.stateFlags(l.request(CatProtocol.stateRequest(), 1_500))
                if (flags != null && flags and 0x01 != 0) throw PrinterException("out of paper or the lid is open")
                job = withContext(Dispatchers.Default) {
                    // The cat dialect takes 384 dots: wider rows (drawn before the dialect was known) are scaled down.
                    val (narrow, nh) = RasterJobs.scale(rows, height, PrinterRaster.WIDTH, width)
                    val image = if (p.rotate) RasterJobs.rotate180(narrow, PrinterRaster.ROW_BYTES, nh, PrinterRaster.WIDTH) else narrow
                    CatProtocol.buildJob(image, nh, profile)
                }
                encoding = RasterJobs.Encoding.LEGACY
                val mark = l.stateMark()
                started = SystemClock.elapsedRealtime()
                l.writeJob(job, progress, flow = true)
                if (profile == PrinterProfile.P1) {
                    // The job ends A1, A8, A3: the A3 is answered when the printer gets there.
                    val done = l.awaitState(mark, 8_000L + (height + CatProtocol.P1_FEED_DOTS) * 25L)
                        ?: throw PrinterException("the printer did not say it had printed")
                    if (done and 0x01 != 0) throw PrinterException("out of paper or the lid is open")
                }
            }
            PrinterDialect.ESCPOS -> {
                encoding = RasterJobs.encodingFor(profile, p.storeBands)
                job = withContext(Dispatchers.Default) { RasterJobs.buildJob(rows, height, profile, p.storeBands, p.rotate, p.cut, p.beep, width) }
                started = SystemClock.elapsedRealtime()
                if (u.cutShort) logInfo(Tag.PRINTER, "Finishing a job cut short on ${p.name}")
                val bytes = if (u.cutShort) RasterJobs.FINISH_CUT_SHORT + job else job
                u.cutShort = true
                l.writeJob(bytes, progress, flow = false, xon = profile.xonXoff)
                u.cutShort = false
            }
        }
        logInfo(Tag.PRINTER, jobLine(p.name, job.size, height, encoding.label, l.pacing.mode.label, SystemClock.elapsedRealtime() - started))
        setStatus(address, PrinterStatus(PrinterStatus.Phase.CONNECTED))
        (l as? BleLink)?.readRssi()
        scheduleClose(address, u)
    }

    /**
     * A network printer: one connection for the job, status asked first, the profile's ESC/POS
     * job as over Bluetooth, closed after. docs/plans/2026-12-13-network-printers.md.
     */
    private suspend fun sendNetwork(address: String, u: Conn, p: SavedPrinter, rows: ByteArray, height: Int, width: Int, progress: (PrintSent) -> Unit = {}) {
        val (host, port) = NetPrinter.parseAddress(address) ?: throw PrinterException("not an address: $address")
        if (!LocalNetwork.isGranted(app) && !LocalNetwork.isLoopback(host)) {
            setStatus(address, PrinterStatus(PrinterStatus.Phase.FAILED, NO_LOCAL_NETWORK))
            throw PrinterException(NO_LOCAL_NETWORK)
        }
        setStatus(address, PrinterStatus(PrinterStatus.Phase.PRINTING))
        val encoding = RasterJobs.encodingFor(p.profile, p.storeBands)
        val job = withContext(Dispatchers.Default) { RasterJobs.buildJob(rows, height, p.profile, p.storeBands, p.rotate, p.cut, p.beep, width) }
        val started = SystemClock.elapsedRealtime()
        val status = try {
            val bytes = if (u.cutShort) RasterJobs.FINISH_CUT_SHORT + job else job
            u.cutShort = true
            NetPrinter.sendJob(host, port, bytes, xon = p.profile.xonXoff, progress = progress).also { u.cutShort = false }
        } catch (e: PrinterException) {
            if (e.message?.contains("offline") == true) setStatus(address, PrinterStatus(PrinterStatus.Phase.OFFLINE))
            if (e.message == NetPrinter.NOT_RECEIPT_PRINTER) setStatus(address, PrinterStatus(PrinterStatus.Phase.FAILED, "not a receipt printer"))
            throw e
        }
        logInfo(Tag.PRINTER, jobLine(p.name, job.size, height, encoding.label, WritePacing.Mode.NETWORK.label, SystemClock.elapsedRealtime() - started))
        setStatus(address, PrinterStatus(if (status == NetPrinter.Status.NONE) PrinterStatus.Phase.NO_STATUS else PrinterStatus.Phase.ONLINE))
    }

    /** How one job on one printer ended. */
    private class Ended(val sent: PrintSent, val error: String?, val permanent: Boolean = false)

    /**
     * Claims [fax] for [address] and prints it there. Null when the claim fails: another printer
     * has it, or it is done. The job is settled by how much was sent, whatever happens. With
     * [only] (PRINT TO, MYSELF) it is claimed for [address] whatever its state and stays with it.
     */
    private suspend fun printOne(address: String, fax: SavedFax, only: Boolean = false): Ended? =
        printOne(address, Printable.Received(fax), only)

    /** A fax a print job is for: received, or sent (docs/plans/2026-12-21-print-and-delete.md). */
    private sealed interface Printable {
        val id: String
        data class Received(val fax: SavedFax) : Printable { override val id get() = fax.id }
        data class Sent(val fax: SentFax) : Printable { override val id get() = fax.id }
    }

    private suspend fun printOne(address: String, fax: Printable, only: Boolean = false): Ended? {
        val machine = Machine.get(app)
        val u = unit(address)
        val name = printer(address)?.displayName ?: address
        val claimed = synchronized(queueLock) {
            val jobs = _jobs.value
            val next = (if (only) jobs.claimOnly(fax.id, address, name) else jobs.claim(fax.id, address, name)) ?: return@synchronized false
            _jobs.value = next
            persist()
            true
        }
        if (!claimed) return null
        var sent = PrintSent.NOTHING
        var ended: Ended? = null
        try {
            val image = try {
                when (fax) {
                    is Printable.Received -> PrintWidth.rows(app, fax.fax, printDots(address), machine.store)
                    is Printable.Sent -> PrintWidth.rows(app, fax.fax, printDots(address), machine.sentStore, machine.store)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                logError(Tag.PRINTER, "${fax.id} has no image to print: ${e.message}")
                ended = Ended(PrintSent.NOTHING, "FAX UNREADABLE", permanent = true)
                null
            }
            if (image != null) {
                val (rows, height, width) = image
                ended = u.jobs.withLock {
                    try {
                        send(address, u, rows, height, width) { sent = it }
                        logInfo(Tag.PRINTER, "Printed ${fax.id} on $name, $height rows")
                        Ended(PrintSent.ALL, null)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        fail(address, u, e)
                        logInfo(Tag.PRINTER, "${fax.id} did not print on $name: ${sent.name.lowercase()} sent")
                        Ended(sent, PrintOnce.reason(e.message))
                    }
                }
            }
        } finally {
            // Cancelled in the middle (the service stopped): settled by what had gone.
            val end = ended ?: Ended(sent, "CUT SHORT")
            if (only) {
                val keep = PrinterBook.receivers(_printers.value, _default.value).any { BackgroundPrinting.sameAddress(it.address, address) }
                changeJobs { it.settleOnly(fax.id, end.sent, end.error, keep, end.permanent) }
            } else {
                changeJobs { it.settle(fax.id, end.sent, end.error, end.permanent) }
            }
            syncUnprinted(listOf(fax.id))
        }
        return ended
    }

    /** The printers that print faxes and can be reached now, as the ordering sees them. */
    private fun candidates(skip: Set<String>): List<PrintOnce.Candidate> {
        val last = _jobs.value.lastPrinted
        return PrinterBook.receivers(_printers.value, _default.value)
            .filter { reachable(it) && it.address.uppercase() !in skip }
            .map { p ->
                val link = unit(p.address).link
                val phase = status(p.address).phase
                PrintOnce.Candidate(
                    address = p.address,
                    bluetooth = p.transport.isBluetooth,
                    connected = if (p.transport.isBluetooth) link != null else phase == PrinterStatus.Phase.ONLINE || phase == PrinterStatus.Phase.NO_STATUS,
                    rssi = (link as? BleLink)?.rssi,
                    isDefault = isDefault(p.address),
                    lastPrinted = last[p.address.trim().uppercase()],
                )
            }
    }

    /**
     * One pass over what waits, oldest first: each fax goes to the nearest printer that can be
     * reached, a held one only to its own. A printer that fails is passed over for the rest of
     * the pass, so what it did not start goes to the next nearest. One pass runs at a time.
     */
    private suspend fun drain() = drainLock.withLock {
        val machine = Machine.get(app)
        machine.reload()
        // Received, then sent, oldest first: a sent fax prints from the same jobs (print-and-delete plan, decision 1).
        val faxes = machine.faxes.value.sortedBy { it.receivedAt }.map { Printable.Received(it) } +
            machine.sent.value.sortedBy { it.sentAt }.map { Printable.Sent(it) }
        val byId = faxes.associateBy { it.id }
        // A fax deleted from the roll has nothing to print.
        if (_jobs.value.jobs.keys.any { it !in byId }) changeJobs { it.kept(byId.keys) }
        val order = faxes.map { it.id }
        val skip = mutableSetOf<String>()
        while (true) {
            val available = PrintOnce.nearest(candidates(skip))
            if (available.isEmpty()) break
            val jobs = _jobs.value
            val pick = order.firstNotNullOfOrNull { id ->
                jobs[id]?.let { PrintOnce.printerFor(it, available) }?.let { id to it }
            } ?: break
            val (id, address) = pick
            val ended = printOne(address, byId.getValue(id)) ?: break
            if (ended.error != null && !ended.permanent) skip += address.uppercase()
        }
    }

    /** [drain], then again after each of [PrintOnce.RETRY_MS] while something that can be reached still waits. */
    private suspend fun printPasses() {
        for (wait in listOf(0L) + PrintOnce.RETRY_MS) {
            if (wait > 0) delay(wait)
            drain()
            if (_jobs.value.waitingCount == 0 || candidates(emptySet()).isEmpty()) break
        }
    }

    /**
     * Called with a fax just received and saved: queued once, for the nearest printer. With
     * [now] false (a poll in the background) it is only queued; the caller prints it.
     */
    suspend fun received(fax: SavedFax, now: Boolean = true) {
        if (PrinterBook.receivers(_printers.value, _default.value).isEmpty()) return
        try {
            changeJobs { it.received(fax.id) }
            syncUnprinted(listOf(fax.id))
            if (now) printPasses()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.PRINTER, "Could not print ${fax.id}: ${e.message}")
        }
    }

    /** PRINT from a fax's menu: prints it again, once, on the nearest printer. */
    fun printLater(fax: SavedFax) {
        if (PrinterBook.receivers(_printers.value, _default.value).isEmpty()) return
        changeJobs { it.again(fax.id) }
        syncUnprinted(listOf(fax.id))
        scope.launch { printPasses() }
    }

    /** PRINT from a sent fax's menu: its drawn sheet, once, on the nearest printer, through the same jobs. */
    fun printLater(fax: SentFax) {
        if (PrinterBook.receivers(_printers.value, _default.value).isEmpty() || !fax.isRendered) return
        changeJobs { it.again(fax.id) }
        scope.launch { printPasses() }
    }

    /** What PRINT shows under it: the printer a fax would go to now. */
    fun printTarget(): String {
        val receivers = PrinterBook.receivers(_printers.value, _default.value).map { it.address }
        val address = PrintOnce.target(PrintOnce.nearest(candidates(emptySet())), receivers)
        return address?.let(::printer)?.displayName?.uppercase() ?: "NEAREST PRINTER"
    }

    /** The printers PRINT TO lists, on or off; empty when it is not offered. */
    fun printToChoices(): List<PrintChoice> {
        val list = _printers.value
        val receivers = PrinterBook.receivers(list, _default.value)
        if (!PrintOnce.offersChoice(list.size, receivers.size)) return emptyList()
        return list.map { p -> PrintChoice(p.address, p.displayName.uppercase(), PrintChoice.detail(p, status(p.address), on = p in receivers)) }
    }

    /**
     * PRINT TO from a fax's menu: once, on [address] alone, on or off
     * (docs/plans/2026-12-29-print-to-menu.md). How it ends is the line under the fax.
     */
    fun printTo(fax: SavedFax, address: String) = printTo(Printable.Received(fax), address)

    fun printTo(fax: SentFax, address: String) {
        if (fax.isRendered) printTo(Printable.Sent(fax), address)
    }

    private fun printTo(fax: Printable, address: String) {
        val p = printer(address) ?: return
        scope.launch {
            val ended = printOne(p.address, fax, only = true) ?: return@launch
            // Still waiting for its printer: tried again as any fax is.
            if (ended.error == null || _jobs.value[fax.id]?.state != PrintJob.State.WAITING) return@launch
            delay(PrintOnce.RETRY_MS.first())
            printPasses()
        }
    }

    /** DELETE on either roll: a print job waiting for [id] is dropped (print-and-delete plan, decision 3). */
    fun deleted(id: String) {
        if (_jobs.value.jobs[id] == null) return
        changeJobs { it.deleted(id) }
    }

    /**
     * Prints [fax] on [address] alone: a self send to one of this phone's printers
     * (docs/plans/2026-12-19-print-to-myself.md, Decision 2). Its job is claimed for that printer
     * directly, never the nearest, on or off. A printer that prints faxes and fails keeps it held,
     * so it prints on its next connect, as a received fax would; one that is off keeps nothing
     * waiting. Returns null when it printed (or is printing now), else the printer's error.
     */
    suspend fun printOnly(fax: SavedFax, address: String): String? {
        val p = printer(address) ?: return "no printer"
        val ended = printOne(p.address, fax, only = true) ?: return null
        if (ended.error == null) return null
        return status(p.address).message ?: ended.error
    }

    suspend fun printTestSheet(address: String): Boolean {
        val u = unit(address)
        return u.jobs.withLock {
            try {
                val p = printer(address) ?: return@withLock false
                // Drawn at the printer's own width, so every dot of a wider head is drawn, not scaled.
                val dots = printDots(address)
                val (rows, height) = withContext(Dispatchers.Default) {
                    val sheet = testSheet(Machine.get(app).config.value?.name, p, dots)
                    val pixels = IntArray(sheet.width * sheet.height)
                    sheet.getPixels(pixels, 0, sheet.width, 0, 0, sheet.width, sheet.height)
                    PrinterRaster.pack(pixels, sheet.width, sheet.height, dots = dots) to sheet.height
                }
                send(address, u, rows, height, dots)
                true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                fail(address, u, e)
                false
            }
        }
    }

    /** Debug builds: printers made up for screenshots, none of them reachable. */
    /** Made-up print jobs, for screens. Not saved. */
    internal fun debugSetJobs(jobs: PrintJobs) {
        _jobs.value = jobs
    }

    internal fun debugReplace(list: List<SavedPrinter>, default: String? = null) {
        savePrinters(list)
        setDefault(default)
    }

    /** The dots a row of [address]'s jobs: see [SavedPrinter.printDots]. */
    private fun printDots(address: String): Int = printer(address)?.printDots ?: PrinterRaster.WIDTH

    /** A test sheet [w] dots wide: what the printer is and how it is reached, and solid, striped and fine patterns. */
    private fun testSheet(machine: String?, p: SavedPrinter, w: Int = PrinterRaster.WIDTH): Bitmap {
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

        /** A network printer's status without Android 17's local network permission. */
        const val NO_LOCAL_NETWORK = "no local network access (nearby devices)"
        val PERMISSIONS = arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        val SERVICE_UUIDS = (BleLink.SERVICES + BleLink.ESC_POS.map { it.first }).map { ParcelUuid(it) }.toSet()

        @Volatile private var instance: Printer? = null

        fun get(context: Context): Printer = instance ?: synchronized(this) {
            instance ?: Printer(context.applicationContext).also { instance = it }
        }
    }
}
