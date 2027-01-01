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
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

/**
 * This phone as a machine: registers, long-polls while the app is open,
 * renders each transmission, saves it, confirms it. One per process.
 */
class Machine private constructor(private val app: Context) {
    val store = FaxStore(File(app.filesDir, "facsimile"))
    private val prefs = MachinePrefs(app)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    private val _config = MutableStateFlow(prefs.load())
    val config: StateFlow<MachineConfig?> = _config.asStateFlow()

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

    private val _signedOut = MutableStateFlow(false)

    /** The server ended this machine's claim: its only number was added to another account. Until the next claim. */
    val signedOut: StateFlow<Boolean> = _signedOut

    // Receipts: VIEWED and PRINTED for the senders (docs/plans/2026-12-20-viewed-printed.md)

    private val receiptPrefs = app.getSharedPreferences("receipts", Context.MODE_PRIVATE)
    private val outboxLock = Any()
    private var outbox = ReceiptOutbox.decode(receiptPrefs.getString("outbox", null)).pruned()
    /** The RECEIPTS setting (decision 9): on unless turned off. */
    private val _receiptsOn = MutableStateFlow(receiptPrefs.getBoolean("on", true))
    val receiptsOn: StateFlow<Boolean> = _receiptsOn.asStateFlow()
    private var receiptJob: Job? = null
    private val onScreen = HashSet<String>()
    private var isActive = false
    private val viewing = HashMap<String, Job>()

    private fun changeReceipts(change: (ReceiptOutbox) -> ReceiptOutbox): Boolean = synchronized(outboxLock) {
        val next = change(outbox)
        if (next == outbox) return false
        outbox = next
        receiptPrefs.edit().putString("outbox", next.encode()).apply()
        true
    }

    /** Off, what waits is dropped and nothing more is recorded. */
    fun setReceipts(on: Boolean) {
        receiptPrefs.edit().putBoolean("on", on).apply()
        _receiptsOn.value = on
        if (!on) changeReceipts { it.cleared() }
    }

    /** The print jobs changed (`Printer.changeJobs`): a job now printed is PRINTED for the sender. */
    fun jobsChanged(before: PrintJobs, after: PrintJobs) {
        val printed = ReceiptOutbox.newlyPrinted(before, after)
        if (printed.isEmpty()) return
        val on = _receiptsOn.value
        if (changeReceipts { o -> printed.fold(o) { acc, id -> acc.record(id, ReceiptOutbox.Event.PRINTED, on) } }) sendReceipts()
    }

    /** The roll drew a received fax's sheet on screen, or scrolled it off. */
    fun sheet(id: String, shown: Boolean) {
        if (shown) onScreen.add(id) else onScreen.remove(id)
        updateViewing()
    }

    /** The app came to the front or left it. In front, what waits is sent. */
    fun setActive(active: Boolean) {
        isActive = active
        updateViewing()
        if (active) {
            changeReceipts { it.pruned() }
            sendReceipts()
            sendDeletes()
        }
    }

    /** A sheet on screen with the app in front for a second is VIEWED (decision 3). */
    private fun updateViewing() {
        val watching = if (isActive) onScreen.toSet() else emptySet()
        viewing.keys.filter { it !in watching }.forEach { viewing.remove(it)?.cancel() }
        for (id in watching) if (id !in viewing) {
            viewing[id] = scope.launch {
                delay(1000)
                viewing.remove(id)
                if (isActive && id in onScreen &&
                    changeReceipts { it.record(id, ReceiptOutbox.Event.VIEWED, _receiptsOn.value) }
                ) sendReceipts()
            }
        }
    }

    private fun confirmedReceipt(tid: String) {
        changeReceipts { it.confirmed(tid) }
        sendReceipts()
    }

    /** Sends what waits, one at a time. A `204` or `404` is done; anything else waits for the next time. */
    fun sendReceipts() {
        if (receiptJob?.isActive == true) return
        val config = _config.value?.takeIf { it.isRegistered } ?: return
        if (synchronized(outboxLock) { outbox.sendable.isEmpty() }) return
        val client = ApiClient(config.server, config.token)
        receiptJob = scope.launch {
            val failed = HashSet<ReceiptOutbox.Report>()
            while (_receiptsOn.value) {
                val report = synchronized(outboxLock) { outbox.sendable.firstOrNull { it !in failed } } ?: break
                try {
                    val kept = withContext(Dispatchers.IO) { client.postReceipt(report.transmission, report.event.wire) }
                    logInfo(Tag.MACHINE, "Receipt ${report.event.wire} for ${report.transmission}: ${if (kept) "recorded" else "none"}")
                    changeReceipts { it.answered(report) }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    logError(Tag.MACHINE, "Receipt for ${report.transmission} failed: ${e.message}")
                    failed.add(report)
                }
            }
        }
    }

    internal fun debugOutbox(): ReceiptOutbox = synchronized(outboxLock) { outbox }

    // Deleting (docs/plans/2026-12-21-print-and-delete.md)

    private val deletePrefs = app.getSharedPreferences("sent-deletes", Context.MODE_PRIVATE)
    private val deletesLock = Any()
    private var deletes = SentDeletes.decode(deletePrefs.getString("pending", null)).pruned()
    private var deleteJob: Job? = null

    private fun changeDeletes(change: (SentDeletes) -> SentDeletes) {
        synchronized(deletesLock) {
            val next = change(deletes)
            if (next == deletes) return
            deletes = next
            deletePrefs.edit().putString("pending", next.encode()).apply()
        }
    }

    /**
     * DELETE on RECEIVED: the fax and its image go from the phone, with a print job waiting for
     * it and a receipt not yet sent. The server has nothing of it left (decision 4). Not while
     * it is printing.
     */
    fun delete(fax: SavedFax) {
        val printer = Printer.get(app)
        if (printer.jobs.value.isPrinting(fax.id) || _printing.value?.id == fax.id) return
        printer.deleted(fax.id)
        changeReceipts { it.deleted(fax.id) }
        store.remove(fax.id)
        synchronized(images) { images.remove(fax.id) }
        forgetHd(fax.id)
        _queue.value = _queue.value.filter { it.id != fax.id }
        onScreen.remove(fax.id)
        updateViewing()
        _faxes.value = store.listFaxes()
        refreshWidgets()
        FaxNotifications.refresh(app)
        logInfo(Tag.MACHINE, "Deleted ${fax.id}")
    }

    /**
     * DELETE on SENT: the record, HTML, JPEGs and PNG go from the phone and a print job waiting
     * for it is dropped. A fax the server may still hold, or hold receipts for, is deleted there
     * too, now or when the server next answers (decisions 5 and 7).
     */
    fun delete(fax: SentFax) {
        val printer = Printer.get(app)
        if (printer.jobs.value.isPrinting(fax.id)) return
        printer.deleted(fax.id)
        sentStore.remove(fax)
        synchronized(sentImages) { sentImages.remove(fax.id) }
        forgetHd("sent-${fax.id}")
        _sent.value = _sent.value.filter { it.id != fax.id }
        changeDeletes { it.deleting(fax) }
        val queued = synchronized(deletesLock) { deletes.pending.any { it.id == fax.id } }
        logInfo(Tag.MACHINE, "Deleted sent ${fax.id}; server delete ${if (queued) "queued" else "not needed"}")
        sendDeletes()
    }

    /** Makes the server deletes that wait, one at a time. A `200` or `404` is done; anything else waits for the next time. */
    fun sendDeletes() {
        if (deleteJob?.isActive == true) return
        val config = _config.value?.takeIf { it.isRegistered } ?: return
        changeDeletes { it.pruned() }
        if (synchronized(deletesLock) { deletes.pending.isEmpty() }) return
        val client = ApiClient(config.server, config.token)
        deleteJob = scope.launch {
            val failed = HashSet<String>()
            while (true) {
                val next = synchronized(deletesLock) { deletes.pending.firstOrNull { it.id !in failed } } ?: break
                try {
                    val found = withContext(Dispatchers.IO) { client.deleteFax(next.id) }
                    logInfo(Tag.MACHINE, "Server delete of ${next.id}: ${if (found) "deleted" else "gone"}")
                    changeDeletes { it.answered(next.id) }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    logError(Tag.MACHINE, "Server delete of ${next.id} failed: ${e.message}")
                    failed.add(next.id)
                }
            }
        }
    }

    internal fun debugDeletes(): SentDeletes = synchronized(deletesLock) { deletes }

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
            logInfo(Tag.MACHINE, "Code requested")
            return CodeRequest(number, codeRequired)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val failure = ClaimFailure.from(e)
            logError(Tag.MACHINE, "Code request failed: ${failure.message}")
            throw failure
        }
    }

    /** True when saving changes only the name of the machine already set up: no code is needed for that. */
    fun isRename(rawNumber: String, server: String): Boolean {
        val current = _config.value ?: return false
        if (!current.isRegistered) return false
        val number = PhoneNumber.address(rawNumber, PhoneNumber.localeRegion()) ?: return false
        return current.number == number && current.server == server
    }

    /**
     * Renames the machine set up already, keeping its claim: on the server first, as faxes it
     * sends are headed with the server's name, then here. Throws [RenameFailure].
     */
    suspend fun rename(name: String) {
        val current = _config.value ?: return
        val clean = RenameFailure.check(name)
        if (clean == current.name) return
        val stored = try {
            ApiClient(current.server, current.token).rename(clean)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val failure = RenameFailure.from(e)
            logError(Tag.MACHINE, "Rename failed: ${failure.message}")
            throw failure
        }
        val next = (_config.value ?: current).copy(name = stored)
        prefs.save(next)
        _config.value = next
        logInfo(Tag.MACHINE, "Renamed machine")
    }

    /** Step 2: claims [rawNumber] with the [code] sent to it. A claimed number takes another machine with a fresh code. */
    suspend fun register(name: String, rawNumber: String, server: String, code: String?) {
        val number = validate(rawNumber, server)
        val trimmed = name.trim()
        try {
            val reg = ApiClient(server).register(trimmed, number, code)
            // The machine this one replaces stops getting pushes before its token goes.
            _config.value?.takeIf { it.isRegistered && it.machineId != reg.id }?.let { Push.unregister(app, it) }
            val next = MachineConfig(server, trimmed, number, reg.id, reg.token, handle = reg.handle, account = reg.account)
            prefs.save(next)
            _config.value = next
            _signedOut.value = false
            logInfo(Tag.MACHINE, "Registered machine ${reg.id}")
            publishShortcuts()
            stopPolling()
            startPolling()
            PollWorker.schedule(app)
            Push.register(app)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val failure = ClaimFailure.from(e)
            logError(Tag.MACHINE, "Register failed: ${failure.message}")
            throw failure
        }
    }

    // Linked numbers (docs/plans/2026-12-14-linked-numbers.md)

    /** Set by the debug `fake_numbers` hook: the account is changed here, without the server. */
    var offlineAccount = false

    private fun keep(account: Account) {
        val next = _config.value?.copy(account = account) ?: return
        prefs.save(next)
        _config.value = next
    }

    /** Reads the account again (FAX NUMBER opening). A failure is logged and the saved account kept. */
    suspend fun refreshAccount() {
        val c = _config.value?.takeIf { it.isRegistered } ?: return
        if (offlineAccount) return
        try {
            keep(ApiClient(c.server, c.token).account())
            logInfo(Tag.MACHINE, "Read the account")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.MACHINE, "Account read failed: ${e.message}")
            signOutIfRefused(e, c.token)
        }
    }

    /**
     * Forgets the claim when the server no longer knows [token], keeping the name, the faxes and
     * the printers: setup then opens again.
     */
    private fun signOutIfRefused(e: Exception, token: String?) {
        // The debug `fake_machine`'s, which no server knows.
        if (BuildConfig.DEBUG && token == "debug-token") return
        val current = _config.value ?: return
        if (e !is ApiError || !e.isSignedOut || current.token != token) return
        val next = current.copy(machineId = null, token = null, handle = null, account = null)
        prefs.save(next)
        Reader.get(app).forget()
        _config.value = next
        _signedOut.value = true
        logInfo(Tag.MACHINE, "Signed out: the server does not know this machine")
    }

    private suspend fun changeAccount(what: String, offline: (Account) -> Account, call: suspend (ApiClient) -> Account) {
        val c = _config.value?.takeIf { it.isRegistered } ?: throw AccountFailure.UnknownMachine
        try {
            val account = if (offlineAccount) offline(c.account ?: Account(c.number, listOf(LinkedNumber(c.number, c.handle, true))))
            else call(ApiClient(c.server, c.token))
            keep(account)
            logInfo(Tag.MACHINE, what)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val failure = AccountFailure.from(e)
            logError(Tag.MACHINE, "$what failed: ${failure.message}")
            throw failure
        }
    }

    /** ADD NUMBER, step 1: a code to [rawNumber], checked and made E.164 as a claim's. Returns the address sent to. */
    suspend fun requestLinkCode(rawNumber: String): String {
        val c = _config.value?.takeIf { it.isRegistered } ?: throw AccountFailure.UnknownMachine
        if (offlineAccount) return PhoneNumber.address(rawNumber, region()) ?: throw AccountFailure.BadNumber
        return try {
            requestCode(rawNumber, c.server).number
        } catch (e: ClaimFailure) {
            throw AccountFailure.from(e)
        }
    }

    /** ADD NUMBER, step 2: links [number] (as [requestLinkCode] returned it) with the [code] sent to it. */
    suspend fun linkNumber(number: String, code: String) =
        changeAccount("Linked a number", { it.adding(number, null) }) { it.linkNumber(number, code) }

    suspend fun removeNumber(number: String) =
        changeAccount("Removed a number", { if (it.numbers.size <= 1) throw AccountFailure.LastNumber else it.removing(number) }) { it.unlinkNumber(number) }

    suspend fun makeDefault(number: String) =
        changeAccount("Made a number the default", { it.makingDefault(number) }) { it.setDefaultNumber(number) }

    /** Takes [config] as this machine without the server (the debug `fake_machine` hook). */
    fun adopt(config: MachineConfig) {
        prefs.save(config)
        _config.value = config
    }

    /** Forgets the machine, its faxes and its recents (debug reset). */
    fun reset() {
        stopPolling()
        // The push token goes from the server first, sent with the machine's token taken now.
        _config.value?.takeIf { it.isRegistered }?.let { Push.unregisterLater(app, it) }
        store.removeAllFaxes()
        sentStore.removeAll()
        _unsent.value = emptyList()
        _sent.value = emptyList()
        changeDeletes { SentDeletes() }
        store.forgetRecents()
        store.forgetPeople()
        _people.value = emptyList()
        prefs.clear()
        Reader.get(app).forget()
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
            // With no machine pollOnce returns at once, and this would spin.
            while (isActive && !needsSetup) {
                try {
                    pollOnce(wait = 25)
                    backoff = 1_000L
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    logError(Tag.MACHINE, "Poll failed: ${e.message}; retry in ${backoff / 1000} s")
                    delay(backoff)
                    backoff = minOf(backoff * 2, 30_000L)
                }
            }
        }
        logInfo(Tag.MACHINE, "Polling started")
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
        val id = config.machineId ?: return false
        val client = ApiClient(config.server, config.token)
        val poll = try {
            client.poll(id, wait)
        } catch (e: ApiError) {
            signOutIfRefused(e, config.token)
            throw e
        }
        learnHandle(poll.handle)
        sendDeletes()
        val text = poll.text ?: return false
        receive(text, client, config, printNow)
        true
    }

    /**
     * Polls without the long wait, [max] transmissions at most, saving each fax marked to print
     * and leaving the printing to the caller. Returns the faxes that came, oldest first. Used
     * with the app closed: by a push, the 15-minute worker, and a printer connecting or appearing.
     */
    suspend fun catchUp(max: Int = BackgroundPrinting.CATCH_UP, wait: Int = 0): List<SavedFax> {
        val before = store.listFaxes().mapTo(HashSet()) { it.id }
        var count = 0
        while (count < max && pollOnce(wait, printNow = false)) count++
        reload()
        val received = _faxes.value.filter { it.id !in before }
        logInfo(Tag.MACHINE, "Caught up: $count transmissions, ${received.size} faxes")
        return received
    }

    /** A machine claimed before handles existed learns its handle from the poll's `Facsimile-Handle` header. */
    private fun learnHandle(handle: String?) {
        val next = _config.value?.withHandle(handle) ?: return
        prefs.save(next)
        _config.value = next
        logInfo(Tag.MACHINE, "Learned handle $handle")
    }

    private suspend fun receive(text: String, client: ApiClient, config: MachineConfig, printNow: Boolean) {
        val t = Transmission.parse(text)
        if (t == null) {
            logError(Tag.MACHINE, "Poll returned JSON that is not a transmission")
            return
        }
        logInfo(Tag.MACHINE, "Transmission ${t.id} ref ${t.ref ?: "-"}, ${t.photos} photos")
        if (store.contains(t.id)) {
            // Rendered before but the confirmation was lost: confirm again.
            if (runCatching { client.confirmPrinted(t.id) }.isSuccess) confirmedReceipt(t.id)
            logInfo(Tag.MACHINE, "Transmission ${t.id} already saved; confirmed printed again")
            return
        }
        try {
            val kept = (0 until t.photos).map { n ->
                val (bytes, type) = client.photo(t.id, n)
                FaxSource.Photo(bytes, type ?: "image/jpeg")
            }
            // Kept with the fax, so a wider printer draws it again at its own width.
            val source = FaxSource(t.raw, kept)
            val photos = source.dataUrls
            // A form the active package does not draw: one manifest check,
            // inside the render's 30 seconds, before it draws plain.
            val started = System.currentTimeMillis()
            RendererPackage.load(app)
            RendererPackage.prepare(t.raw.optString("html")) { RendererPackage.check(app, config.server, "unknown form") }
            val left = 30_000L - (System.currentTimeMillis() - started)
            val result = FaxRenderer.render(app, t.raw, photos, config.width, timeoutMs = left)
            val saved = store.saveFax(t.id, result.png, result.bitmap.width, result.bitmap.height, t.ref, t.from, t.date, source = source)
            logInfo(Tag.MACHINE, "Saved ${t.id} as ${saved.width}x${saved.height} PNG")
            // Queued for its printer before the server is told: a confirmation that fails does not
            // lose the print. The server offers the fax again and it is confirmed then.
            // A MYSELF fax tells nobody (viewed-printed plan, decision 3).
            if (!t.raw.optBoolean("self", false)) changeReceipts { it.receivedFax(t.id) }
            Printer.get(app).received(saved, now = false)
            try {
                val status = client.confirmPrinted(t.id)
                logInfo(Tag.MACHINE, "Confirmed ${t.id} printed: $status")
                confirmedReceipt(t.id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                logError(Tag.MACHINE, "Could not confirm ${t.id}: ${e.message}")
            }
            refreshWidgets()
            arrive(saved)
            // On paper too, once, on the nearest printer; one that does not print waits and is tried again.
            Printer.get(app).received(saved, now = printNow)
            // And on the e-reader's sleep screen, if one is set up. Never throws.
            Reader.get(app).received(t.raw, photos)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val reason = e.message ?: e.javaClass.simpleName
            logError(Tag.MACHINE, "Transmission ${t.id} failed: $reason")
            try {
                val status = client.reportFailed(t.id, reason)
                logInfo(Tag.MACHINE, "Reported ${t.id} failed: $status")
            } catch (e2: Exception) {
                logError(Tag.MACHINE, "Could not report failed: ${e2.message}")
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
        reloadSent()
    }

    // Sent (docs/plans/2026-12-13-sent-faxes.md)

    val sentStore = SentStore(store.root)
    private val _sent = MutableStateFlow(sentStore.list())
    /** Every fax this phone sent and kept, oldest first. */
    val sent: StateFlow<List<SentFax>> = _sent.asStateFlow()
    private var sentJob: Job? = null

    fun reloadSent() {
        _sent.value = sentStore.list()
    }

    /** SENT is showing: reread, draw the faxes not yet drawn, then ask the server how far each got. */
    fun refreshSent() {
        if (sentJob?.isActive == true) return
        sentJob = scope.launch {
            reloadSent()
            renderSent()
            reportSent()
        }
    }

    // The FAX view (docs/plans/2026-12-30-draw-and-stickers.md, "Sending"). Kept here, not in the
    // activity, so that a send goes on with the view closed and a turn of the phone loses nothing.

    /** The FAX view open over the roll, or waiting under another sheet. */
    private val _composing = MutableStateFlow<Composer?>(null)
    val composing: StateFlow<Composer?> = _composing.asStateFlow()
    /** Faxes that were not sent, to open again, oldest first. */
    private val _unsent = MutableStateFlow<List<Composer>>(emptyList())
    val unsent: StateFlow<List<Composer>> = _unsent.asStateFlow()

    /** Opens [composer] in the FAX view. One not sent that was open there waits to open again. */
    fun compose(composer: Composer) {
        _composing.value?.takeIf { it !== composer }?.let { if (it.state is SendState.Failed) _unsent.value += it else it.close() }
        _composing.value = composer
    }

    /** The next fax to open again, taken off the list. */
    fun reopenUnsent(): Boolean {
        val next = _unsent.value.firstOrNull() ?: return false
        _unsent.value -= next
        compose(next)
        return true
    }

    /** The FAX view closed with nothing sent from here. */
    fun doneComposing() {
        _composing.value?.close()
        _composing.value = null
    }

    /**
     * SEND: the view is closed, and the fax comes out of the slot in SENT once it has gone
     * ([arriving]). One that does not go opens again as it was, with what went wrong.
     */
    fun send(composer: Composer) {
        _composing.compareAndSet(composer, null)
        scope.launch {
            val sent = composer.send()
            if (sent != null) {
                composer.close()
                showSent(sent.id)
            } else {
                reloadSent()
                _unsent.value += composer
            }
        }
    }

    /** The fax just sent, coming out of the slot in SENT; null once it is out. */
    private val _arriving = MutableStateFlow<String?>(null)
    val arriving: StateFlow<String?> = _arriving.asStateFlow()

    private suspend fun showSent(id: String) {
        val list = sentStore.list()
        // Not kept, so there is nothing to feed.
        if (list.none { it.id == id }) return
        _arriving.value = id
        _sent.value = list
        renderSent()
        // It could not be drawn: it is shown by its number.
        if (_sent.value.none { it.id == id && it.isRendered }) arrived(id)
        refreshSent()
    }

    fun arrived(id: String) {
        _arriving.compareAndSet(id, null)
    }

    /** Draws a fax sent while SENT is showing. */
    fun drawSent() {
        scope.launch { renderSent() }
    }

    // One at a time: refreshSent and drawSent may both ask, and the second finds nothing left.
    private val drawLock = Mutex()

    private suspend fun renderSent() = drawLock.withLock {
        val dots = _config.value?.width ?: 384
        for (fax in _sent.value.filter { !it.isRendered }) {
            val html = withContext(Dispatchers.IO) { sentStore.html(fax) } ?: continue
            try {
                val photos = withContext(Dispatchers.IO) {
                    (0 until fax.photos).mapNotNull { n ->
                        sentStore.photoFile(fax, n).takeIf { it.exists() }?.let { FaxRenderer.dataUrl(it.readBytes(), fax.photoType(n)) }
                    }
                }
                val result = FaxRenderer.render(app, SentStatus.transmission(fax, html), photos, dots)
                val next = fax.copy(width = result.bitmap.width, height = result.bitmap.height)
                withContext(Dispatchers.IO) {
                    sentStore.savePng(fax, result.png)
                    sentStore.update(next)
                }
                replaceSent(next)
                logInfo(Tag.MACHINE, "Drew sent ${fax.id} as ${next.width}x${next.height}")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                logError(Tag.MACHINE, "Could not draw sent ${fax.id}: ${e.message}")
            }
        }
    }

    private suspend fun reportSent() {
        val config = _config.value
        val client = config?.takeIf { it.isRegistered }?.let { ApiClient(it.server, it.token) }
        for (fax in _sent.value.filter { !it.isSettled }) {
            val next = SentStatus.expired(fax) ?: if (client != null && SentStatus.worthAsking(fax)) {
                try {
                    // Every transmission done: only the receipts say more.
                    var got = fax
                    var gone = fax.isDelivered
                    if (!gone) {
                        val report = client.report(fax.id)
                        if (report != null) got = SentStatus.applying(report, fax) else gone = true
                    }
                    if (SentStatus.wantsReceipts(got, gone)) client.receipts(fax.id)?.let { got = SentStatus.applyingReceipts(it, got) }
                    // Gone with no receipt (sent before receipts, or their 404): DELIVERED as before.
                    if (gone) SentStatus.applyingGone(got) else got
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    logError(Tag.MACHINE, "Report on ${fax.id} failed: ${e.message}")
                    null
                }
            } else null
            if (next == null || next == fax) continue
            withContext(Dispatchers.IO) { sentStore.update(next) }
            replaceSent(next)
        }
    }

    private fun replaceSent(fax: SentFax) {
        _sent.value = _sent.value.map { if (it.id == fax.id) fax else it }
    }

    private val sentImages = HashMap<String, Bitmap?>()

    fun image(fax: SentFax): Bitmap? = synchronized(sentImages) {
        if (!fax.isRendered) return null
        sentImages.getOrPut(fax.id) { BitmapFactory.decodeFile(sentStore.imageFile(fax).path) }
    }

    fun refreshWidgets() {
        scope.launch { FaxWidget.refresh(app) }
    }

    private val images = HashMap<String, Bitmap?>()

    fun image(fax: SavedFax): Bitmap? = synchronized(images) {
        images.getOrPut(fax.id) { BitmapFactory.decodeFile(store.imageFile(fax).path) }
    }

    // HD PREVIEWS

    private val previewPrefs = app.getSharedPreferences("previews", Context.MODE_PRIVATE)
    /** HD PREVIEWS: the roll and the FAX sheet at 576 dots, not 384 ([PreviewDots]). Off unless turned on. */
    private val _hdPreviews = MutableStateFlow(previewPrefs.getBoolean("hd", false))
    val hdPreviews: StateFlow<Boolean> = _hdPreviews.asStateFlow()
    /** The faxes on the roll drawn in HD, by ID; a sent fax's is `sent-` and its ID. */
    private val _hdImages = MutableStateFlow<Map<String, Bitmap>>(emptyMap())
    val hdImages: StateFlow<Map<String, Bitmap>> = _hdImages.asStateFlow()
    /** Asked for once: being drawn, drawn, or with no HD drawing to be had. Main thread only. */
    private val hdAsked = HashSet<String>()

    fun setHdPreviews(on: Boolean) {
        previewPrefs.edit().putBoolean("hd", on).apply()
        _hdPreviews.value = on
        _hdImages.value = emptyMap()
        hdAsked.clear()
    }

    /**
     * Draws a fax on the roll in HD, as a 576-dot printer prints it, and shows it once drawn.
     * One whose source was not kept stays in SD.
     */
    fun showHd(fax: SavedFax) = showHd(fax.id) { PrintWidth.rows(app, fax, PreviewDots.HD, store) }

    fun showHd(fax: SentFax) {
        if (fax.isRendered) showHd("sent-${fax.id}") { PrintWidth.rows(app, fax, PreviewDots.HD, sentStore, store) }
    }

    private fun showHd(key: String, rows: suspend () -> PrintWidth.Rows) {
        if (!_hdPreviews.value || !hdAsked.add(key)) return
        scope.launch {
            val drawn = try {
                rows()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                logError(Tag.MACHINE, "Could not draw $key in HD: ${e.message}")
                return@launch
            }
            if (drawn.width != PreviewDots.HD) return@launch
            val image = withContext(Dispatchers.Default) {
                // Half the memory of ARGB; the sheet is only black and white.
                Bitmap.createBitmap(PrinterRaster.unpack(drawn.rows, drawn.width, drawn.height), drawn.width, drawn.height, Bitmap.Config.RGB_565)
            }
            // Turned off, or deleted, while it was drawn.
            if (_hdPreviews.value && key in hdAsked) _hdImages.value += key to image
        }
    }

    private fun forgetHd(key: String) {
        hdAsked.remove(key)
        _hdImages.value -= key
    }

    // People

    private val _people = MutableStateFlow(store.people())
    val people: StateFlow<List<Person>> = _people.asStateFlow()

    /** Saves [person], replacing one with the same handle. */
    fun save(person: Person) {
        _people.value = store.savePerson(person)
        logInfo(Tag.MACHINE, "Saved person ${person.handle}")
    }

    /** A link opened before setup, kept until the machine is claimed. */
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
        Shortcuts.publish(app, list, ownShortcut())
    }

    /** The address MYSELF stands for in the share sheet: this machine's number, once claimed. */
    private fun ownShortcut(): String? = _config.value?.takeIf { it.isRegistered }?.number

    /** Publishes the share shortcuts again: after a claim, and at launch for machines claimed before MYSELF was one. */
    fun publishShortcuts() {
        Shortcuts.publish(app, store.recentRecipients(), ownShortcut())
    }

    companion object {
        const val SIGNED_OUT = "ANOTHER PHONE ADDED THIS PHONE'S FAX NUMBER. CLAIM A NUMBER TO GET FAXES HERE."

        @Volatile private var instance: Machine? = null

        fun get(context: Context): Machine {
            // Every entry point (activities, workers, push) gets the machine
            // first, so the renderer package is read here before any picker.
            RendererPackage.load(context.applicationContext)
            return instance ?: synchronized(this) {
                instance ?: Machine(context.applicationContext).also { instance = it }
            }
        }

        fun newId(): String = UUID.randomUUID().toString().lowercase()
    }
}
