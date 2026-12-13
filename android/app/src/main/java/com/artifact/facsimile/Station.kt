package com.artifact.facsimile

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.util.UUID

/**
 * This phone as a station: registers, long-polls while the app is open,
 * renders each transmission, saves it, confirms it. One per process.
 */
class Station private constructor(private val app: Context) {
    val store = FaxStore(File(app.filesDir, "facsimile"))
    private val prefs = StationPrefs(app)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    private val _config = MutableStateFlow(prefs.load())
    val config: StateFlow<StationConfig?> = _config.asStateFlow()

    /** Every fax on the roll, oldest first. */
    private val _faxes = MutableStateFlow(store.listFaxes())
    val faxes: StateFlow<List<SavedFax>> = _faxes.asStateFlow()

    /** The fax now feeding out of the slot, if any, and those waiting to. */
    private val _printing = MutableStateFlow<SavedFax?>(null)
    val printing: StateFlow<SavedFax?> = _printing.asStateFlow()
    private val _queue = MutableStateFlow<List<SavedFax>>(emptyList())
    val queue: StateFlow<List<SavedFax>> = _queue.asStateFlow()

    private var pollJob: Job? = null
    private val pollLock = Mutex()
    val isPolling: Boolean get() = pollJob?.isActive == true

    val needsSetup: Boolean get() = _config.value?.isRegistered != true

    // Setup

    /** Checks what the sheet holds: the number (or address) made E.164, and the server. */
    private fun validate(rawNumber: String, server: String): String {
        val number = PhoneNumber.address(rawNumber, PhoneNumber.localeRegion()) ?: throw ClaimFailure.BadNumber
        val url = runCatching { java.net.URL(server) }.getOrNull()
        if (url == null || url.protocol !in setOf("http", "https")) throw ClaimFailure.BadServer
        return number
    }

    /** What [requestCode] returns: the number as sent to, and whether a code is needed (the review account needs none). */
    data class CodeRequest(val number: String, val codeRequired: Boolean)

    /** Step 1: asks [server] to send a code to [rawNumber]. The number is E.164, or a lower-cased address. */
    suspend fun requestCode(rawNumber: String, server: String): CodeRequest {
        val number = validate(rawNumber, server)
        try {
            val codeRequired = ApiClient(server).requestCode(number)
            logInfo(Tag.STATION, "Code requested")
            return CodeRequest(number, codeRequired)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val failure = ClaimFailure.from(e)
            logError(Tag.STATION, "Code request failed: ${failure.message}")
            throw failure
        }
    }

    /** True when saving changes only the name of the station already set up: no code is needed for that. */
    fun isRename(rawNumber: String, server: String): Boolean {
        val current = _config.value ?: return false
        if (!current.isRegistered) return false
        val number = PhoneNumber.address(rawNumber, PhoneNumber.localeRegion()) ?: return false
        return current.number == number && current.server == server
    }

    /** Renames the station set up already, keeping its claim. */
    fun rename(name: String) {
        val current = _config.value ?: return
        val next = current.copy(name = name.trim())
        prefs.save(next)
        _config.value = next
    }

    /** Step 2: claims [rawNumber] with the [code] sent to it. A claimed number takes another station with a fresh code. */
    suspend fun register(name: String, rawNumber: String, server: String, code: String?) {
        val number = validate(rawNumber, server)
        val trimmed = name.trim()
        try {
            val reg = ApiClient(server).register(trimmed, number, code)
            val next = StationConfig(server, trimmed, number, reg.id, reg.token, handle = reg.handle)
            prefs.save(next)
            _config.value = next
            logInfo(Tag.STATION, "Registered station ${reg.id}")
            stopPolling()
            startPolling()
            PollWorker.schedule(app)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val failure = ClaimFailure.from(e)
            logError(Tag.STATION, "Register failed: ${failure.message}")
            throw failure
        }
    }

    /** Takes [config] as this station without the server (the debug `fake_station` hook). */
    fun adopt(config: StationConfig) {
        prefs.save(config)
        _config.value = config
    }

    /** Forgets the station, its faxes and its recents (debug reset). */
    fun reset() {
        stopPolling()
        store.removeAllFaxes()
        store.forgetRecents()
        store.forgetPeople()
        _people.value = emptyList()
        prefs.clear()
        _config.value = null
        _queue.value = emptyList()
        _printing.value = null
        reload()
        Shortcuts.publish(app, emptyList())
        refreshWidgets()
    }

    // Receiving

    fun startPolling() {
        if (pollJob?.isActive == true || _config.value?.isRegistered != true) return
        pollJob = scope.launch {
            var backoff = 1_000L
            while (isActive) {
                try {
                    pollOnce(wait = 25)
                    backoff = 1_000L
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    logError(Tag.STATION, "Poll failed: ${e.message}; retry in ${backoff / 1000} s")
                    delay(backoff)
                    backoff = minOf(backoff * 2, 30_000L)
                }
            }
        }
        logInfo(Tag.STATION, "Polling started")
    }

    fun stopPolling() {
        pollJob?.cancel()
        pollJob = null
    }

    /**
     * One poll. Returns true when a transmission came and was handled. With
     * [printNow] false a fax is marked to print and left for the caller.
     */
    suspend fun pollOnce(wait: Int, printNow: Boolean = true): Boolean = pollLock.withLock {
        val config = _config.value ?: return false
        val id = config.stationId ?: return false
        val client = ApiClient(config.server, config.token)
        val poll = client.poll(id, wait)
        learnHandle(poll.handle)
        val text = poll.text ?: return false
        receive(text, client, config, printNow)
        true
    }

    /** A station claimed before handles existed learns its handle from the poll's `Facsimile-Handle` header. */
    private fun learnHandle(handle: String?) {
        val next = _config.value?.withHandle(handle) ?: return
        prefs.save(next)
        _config.value = next
        logInfo(Tag.STATION, "Learned handle $handle")
    }

    private suspend fun receive(text: String, client: ApiClient, config: StationConfig, printNow: Boolean) {
        val t = Transmission.parse(text)
        if (t == null) {
            logError(Tag.STATION, "Poll returned JSON that is not a transmission")
            return
        }
        logInfo(Tag.STATION, "Transmission ${t.id} ref ${t.ref ?: "-"}, ${t.photos} photos")
        if (store.contains(t.id)) {
            // Rendered before but the confirmation was lost: confirm again.
            runCatching { client.confirmPrinted(t.id) }
            logInfo(Tag.STATION, "Transmission ${t.id} already saved; confirmed printed again")
            return
        }
        try {
            val photos = (0 until t.photos).map { n ->
                val (bytes, type) = client.photo(t.id, n)
                FaxRenderer.dataUrl(bytes, type)
            }
            val result = FaxRenderer.render(app, t.raw, photos, config.width)
            val saved = store.saveFax(t.id, result.png, result.bitmap.width, result.bitmap.height, t.ref, t.from, t.date)
            logInfo(Tag.STATION, "Saved ${t.id} as ${saved.width}x${saved.height} PNG")
            val status = client.confirmPrinted(t.id)
            logInfo(Tag.STATION, "Confirmed ${t.id} printed: $status")
            refreshWidgets()
            arrive(saved)
            // On paper too, if a printer is attached; a fax that does not print is marked and tried again later.
            Printer.get(app).received(saved, now = printNow)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val reason = e.message ?: e.javaClass.simpleName
            logError(Tag.STATION, "Transmission ${t.id} failed: $reason")
            try {
                val status = client.reportFailed(t.id, reason)
                logInfo(Tag.STATION, "Reported ${t.id} failed: $status")
            } catch (e2: Exception) {
                logError(Tag.STATION, "Could not report failed: ${e2.message}")
            }
        }
    }

    // The roll

    /** Adds a saved fax to the roll and queues its arrival animation. */
    fun arrive(fax: SavedFax) {
        if (_faxes.value.none { it.id == fax.id }) _faxes.value = _faxes.value + fax
        _queue.value = _queue.value + fax
        advancePrinting()
    }

    private fun advancePrinting() {
        if (_printing.value != null || _queue.value.isEmpty()) return
        _printing.value = _queue.value.first()
        _queue.value = _queue.value.drop(1)
    }

    fun finishedPrinting() {
        _printing.value = null
        advancePrinting()
    }

    fun reload() {
        _faxes.value = store.listFaxes()
    }

    fun refreshWidgets() {
        scope.launch { FaxWidget.refresh(app) }
    }

    private val images = HashMap<String, Bitmap?>()

    fun image(fax: SavedFax): Bitmap? = synchronized(images) {
        images.getOrPut(fax.id) { BitmapFactory.decodeFile(store.imageFile(fax).path) }
    }

    // People

    private val _people = MutableStateFlow(store.people())
    val people: StateFlow<List<Person>> = _people.asStateFlow()

    /** Saves [person], replacing one with the same handle. */
    fun save(person: Person) {
        _people.value = store.savePerson(person)
        logInfo(Tag.STATION, "Saved person ${person.handle}")
    }

    /** A link opened before setup, kept until the station is claimed. */
    private val linkPrefs = app.getSharedPreferences("links", Context.MODE_PRIVATE)

    var pendingLink: DeepLink?
        get() = linkPrefs.getString("url", null)?.let { DeepLink.parse(it) }
        set(value) {
            linkPrefs.edit().apply {
                if (value == null) remove("url") else putString("url", "facsimile://to/${value.handle}/" + java.net.URLEncoder.encode(value.name.orEmpty(), "UTF-8").replace("+", "%20"))
            }.commit()
        }

    // Sending

    fun region(): String? = PhoneNumber.regionOfE164(_config.value?.number) ?: PhoneNumber.localeRegion()

    /** Remembers a recipient faxed and republishes the share shortcuts. */
    fun remember(recipient: Recipient) {
        val list = store.rememberRecipient(recipient)
        Shortcuts.publish(app, list)
    }

    companion object {
        @Volatile private var instance: Station? = null

        fun get(context: Context): Station = instance ?: synchronized(this) {
            instance ?: Station(context.applicationContext).also { instance = it }
        }

        fun newId(): String = UUID.randomUUID().toString().lowercase()
    }
}
