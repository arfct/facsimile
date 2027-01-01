import Foundation
import UIKit
import WidgetKit
import UserNotifications

/// This phone as a machine: registers, long-polls while the app is open,
/// renders each transmission, saves it, confirms it.
@MainActor
@Observable
final class Machine {
    let store: FaxStore
    var config: MachineConfig?
    /// Every fax on the roll, oldest first.
    var faxes: [SavedFax] = []
    /// The fax now feeding out of the slot, if any.
    var printing: SavedFax?
    /// Set to show the arrival of a fax already in `faxes`.
    var printQueue: [SavedFax] = []
    /// Every fax this phone sent and kept, oldest first (docs/plans/2026-12-13-sent-faxes.md).
    var sent: [SentFax] = []

    /// The receipt printers added.
    let printer: PrinterService
    /// The printers added by server (`ADD BY SERVER`), which the server
    /// prints on, not this phone.
    let serverPrinters = ServerPrinters()
    /// Each fax's print job: one per fax, on one printer.
    /// docs/plans/2026-12-19-print-once-nearest.md.
    private(set) var jobs = PrintJobs()
    /// Printers printing what goes to them now, one fax after another.
    @ObservationIgnored private var draining: Set<UUID> = []
    /// Printers that just failed, passed over until the time given.
    @ObservationIgnored private var avoid: [UUID: Date] = [:]
    /// Transmissions being received now: a second poll's copy is refused.
    @ObservationIgnored private var receiving: Set<String> = []

    private var pollTask: Task<Void, Never>?
    /// The short poll going now (`pollBriefly`), which others wait on.
    @ObservationIgnored private var briefPoll: Task<Int, Error>?
    /// The poll on a printer connect (push plan, decision 11).
    @ObservationIgnored private var connectPoll: Task<Void, Never>?
    /// This install's APNs token in hex, once iOS has given it.
    @ObservationIgnored var deviceToken: String?
    /// The Live Activity push-to-start token, hex (live-activities plan,
    /// decision 4).
    @ObservationIgnored var startToken: String?
    /// VIEWED and PRINTED for the senders, waiting or sent (`Receipts.swift`).
    @ObservationIgnored private var outbox = ReceiptOutbox()
    /// The RECEIPTS setting, on by default.
    private(set) var receiptsOn = ReceiptsSetting.isOn()
    /// The NOTIFICATIONS switch as the person left it, and what iOS allows
    /// (`Push.swift`). It shows on only with both.
    var notificationsWanted = NotificationsSetting.isWanted()
    var notificationsAllowed: UNAuthorizationStatus = .notDetermined
    /// The push token was sent since launch.
    @ObservationIgnored var pushSentSinceLaunch = false
    @ObservationIgnored private var receiptTask: Task<Void, Never>?
    /// Sent faxes deleted here, still to delete on the server (`SentDeletes.swift`).
    @ObservationIgnored private var deletes = SentDeletes()
    @ObservationIgnored private var deleteTask: Task<Void, Never>?
    /// Received faxes whose sheet is on screen, and the app in front.
    @ObservationIgnored private var onScreen: Set<String> = []
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var viewing: [String: Task<Void, Never>] = [:]

    init(store: FaxStore = .shared, printer: PrinterService = PrinterService()) {
        self.store = store
        self.printer = printer
        self.config = store.loadConfig()
        self.hdPreviews = store.hdPreviews
        self.faxes = store.listFaxes()
        self.sent = store.listSent()
        self.jobs = Self.loadJobs(store: store, printer: printer, faxes: faxes, sent: Set(sent.map(\.id)))
        self.outbox = store.loadReceipts().pruned()
        self.deletes = store.loadSentDeletes().pruned()
        printer.onReady = { [weak self] id in self?.printerReady(id) }
        printer.onListChange = { [store] list, _ in
            store.saveLocalPrinters(list.map(\.local))
        }
        store.saveLocalPrinters(printer.printers.map(\.local))
        printer.start()
    }

    var needsSetup: Bool { config?.isRegistered != true }

    /// The server ended this machine's claim: its only number was added to
    /// another account. Until the next claim.
    private(set) var signedOut = false
    static let signedOutNote = "ANOTHER PHONE ADDED THIS PHONE'S FAX NUMBER. CLAIM A NUMBER TO GET FAXES HERE."

    // MARK: Setup

    /// Step 1 of setup: checks the number and server and asks the server to
    /// text a code to the number. Returns the number in E.164, and whether a
    /// code is needed (the review account needs none).
    func requestCode(number rawNumber: String, server: String) async throws -> (number: String, codeRequired: Bool) {
        let (number, url) = try Self.validate(number: rawNumber, server: server)
        do {
            let codeRequired = try await APIClient(server: url).requestCode(number: number)
            Log.machine.info("Code requested")
            return (number, codeRequired)
        } catch {
            let failure = ClaimFailure.from(error)
            Log.machine.error("Code request failed: \(String(describing: failure), privacy: .public)")
            throw failure
        }
    }

    /// True when saving changes only the name of the machine already set up:
    /// no code is needed for that.
    func isRename(number rawNumber: String, server: String) -> Bool {
        guard let current = config, current.isRegistered,
              let number = PhoneNumber.address(rawNumber, region: PhoneNumber.localeRegion) else { return false }
        return current.number == number && current.server == server
    }

    /// Renames the machine set up already, keeping its claim: on the server
    /// first, as faxes it sends are headed with the server's name, then here.
    func rename(_ name: String) async throws {
        guard var current = config, let client = APIClient(config: current) else { return }
        let name = try RenameFailure.check(name)
        if name == current.name { return }
        do {
            current.name = try await client.rename(name: name)
        } catch {
            let failure = RenameFailure.from(error)
            Log.machine.error("Rename failed: \(String(describing: failure), privacy: .public)")
            throw failure
        }
        try store.saveConfig(current)
        config = current
        Log.machine.info("Renamed machine")
    }

    /// Step 2 of setup: claims `number` for this phone with the code texted to
    /// it, or with none when the server said none is needed.
    func register(name: String, number rawNumber: String, server: String, code: String?) async throws {
        let (number, url) = try Self.validate(number: rawNumber, server: server)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let reg = try await APIClient(server: url).register(name: name, number: number, code: code)
            let next = MachineConfig(server: server, name: name, number: number, machineID: reg.id, token: reg.token,
                                     handle: reg.handle, account: reg.account)
            // The machine claimed before stops getting pushes while its
            // token is still here.
            if let old = config, old.machineID != reg.id { await forgetPush(old) }
            try store.saveConfig(next)
            stopPolling()
            config = next
            signedOut = false
            Log.machine.info("Registered machine \(reg.id, privacy: .public)")
            startPolling()
            pushAfterClaim()
        } catch {
            let failure = ClaimFailure.from(error)
            Log.machine.error("Register failed: \(String(describing: failure), privacy: .public)")
            throw failure
        }
    }

    // MARK: Linked numbers

    /// Asks the server for the account and keeps it. A failure keeps the
    /// account as last answered.
    func refreshAccount() async {
        guard let current = config, current.isRegistered, let client = APIClient(config: current) else { return }
        do {
            keep(try await client.account())
        } catch {
            signOut(ifRefused: error, token: current.token)
            Log.machine.error("Account not read: \(String(describing: AccountFailure.from(error)), privacy: .public)")
        }
    }

    /// Forgets the claim when the server no longer knows `token`, keeping the
    /// name, the faxes and the printers: setup then opens again.
    private func signOut(ifRefused error: Error, token: String?) {
        #if DEBUG
        // FACSIMILE_FAKE_MACHINE's, which no server knows.
        if token == "fake-token" { return }
        #endif
        guard let api = error as? APIError, api.isSignedOut, var current = config, current.token == token else { return }
        current.machineID = nil
        current.token = nil
        current.handle = nil
        current.reader = nil
        current.account = nil
        do {
            try store.saveConfig(current)
        } catch {
            Log.machine.error("Could not save the sign-out: \(error.localizedDescription, privacy: .public)")
        }
        config = current
        signedOut = true
        Log.machine.info("Signed out: the server does not know this machine")
    }

    /// Asks for a code to an address to add, as a claim does. Returns the
    /// address normalised, and whether a code is needed.
    func requestLinkCode(number rawNumber: String) async throws -> (number: String, codeRequired: Bool) {
        guard let current = config else { throw AccountFailure.unknownMachine }
        return try await requestCode(number: rawNumber, server: current.server)
    }

    /// Adds the address with the code sent to it.
    func linkNumber(_ number: String, code: String?) async throws {
        try await changeAccount("Link") { try await $0.linkNumber(number, code: code) }
    }

    /// Takes an address off the account.
    func unlinkNumber(_ number: String) async throws {
        try await changeAccount("Unlink") { try await $0.unlinkNumber(number) }
    }

    /// Makes an address the one faxes go out from.
    func makeDefault(_ number: String) async throws {
        try await changeAccount("Default") { try await $0.setDefault(number) }
    }

    private func changeAccount(_ what: String, _ call: (APIClient) async throws -> Account) async throws {
        guard let current = config, let client = APIClient(config: current) else { throw AccountFailure.unknownMachine }
        do {
            keep(try await call(client))
            Log.machine.info("\(what, privacy: .public): account changed")
        } catch {
            let failure = AccountFailure.from(error)
            Log.machine.error("\(what, privacy: .public) failed: \(String(describing: failure), privacy: .public)")
            throw failure
        }
    }

    /// Keeps the account as the server answered it.
    func keep(_ account: Account) {
        guard var current = config, current.account != account else { return }
        current.account = account
        do {
            try store.saveConfig(current)
            config = current
        } catch {
            Log.machine.error("Could not save the account: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func validate(number rawNumber: String, server: String) throws -> (String, URL) {
        guard let number = PhoneNumber.address(rawNumber, region: PhoneNumber.localeRegion) else {
            throw ClaimFailure.badNumber
        }
        guard let url = URL(string: server), url.scheme != nil else { throw ClaimFailure.badServer }
        return (number, url)
    }

    // MARK: Receiving

    func startPolling() {
        guard pollTask == nil, config?.isRegistered == true else { return }
        pollTask = Task { [weak self] in
            var backoff: Double = 1
            while !Task.isCancelled {
                guard let self else { return }
                // With no machine, pollOnce returns at once: the loop would
                // hold the main thread.
                guard self.config?.isRegistered == true else {
                    self.pollTask = nil
                    return
                }
                do {
                    let got = try await self.pollOnce(wait: 25)
                    backoff = 1
                    if !got { continue }
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled { return }
                    Log.machine.error("Poll failed: \(error.localizedDescription, privacy: .public); retry in \(backoff) s")
                    try? await Task.sleep(for: .seconds(backoff))
                    backoff = min(backoff * 2, 30)
                }
            }
        }
        Log.machine.info("Polling started")
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// One poll. Returns true when a transmission came and was handled.
    @discardableResult
    func pollOnce(wait: Int) async throws -> Bool {
        guard let config, let id = config.machineID, let client = APIClient(config: config) else { return false }
        let data: Data?
        let handle: String?
        do {
            (data, handle) = try await client.poll(machineID: id, wait: wait)
        } catch {
            signOut(ifRefused: error, token: config.token)
            throw error
        }
        learn(handle: handle)
        sendDeletes()
        guard let data else { return false }
        await receive(data, client: client)
        return true
    }

    /// Polls with no long wait until nothing comes or `most` transmissions
    /// have, the first poll waiting `wait` seconds. Returns how many came.
    /// One short poll at a time: a second caller waits for the first's.
    func pollBriefly(wait: Int, most: Int) async throws -> Int {
        if let briefPoll { return try await briefPoll.value }
        let task = Task { () throws -> Int in
            var got = 0
            while got < most, try await self.pollOnce(wait: got == 0 ? wait : 0) { got += 1 }
            return got
        }
        briefPoll = task
        defer { briefPoll = nil }
        return try await task.value
    }

    /// The app is in front with its long poll going: that poll gets what
    /// the server has, and no other poll is needed.
    private var longPolling: Bool {
        pollTask != nil && UIApplication.shared.applicationState == .active
    }

    /// Whether a printer connect, a silent push or a background refresh
    /// polls the server: when a machine is claimed and the long poll of the
    /// app in front is not going.
    nonisolated static func pollsBriefly(claimed: Bool, longPolling: Bool) -> Bool {
        claimed && !longPolling
    }

    /// A silent push or a background refresh (push plan, decision 9): a
    /// short poll, then waiting until 25 s from the start for the printers
    /// to print what came.
    func fetchInBackground(_ why: String) async -> BackgroundFetch {
        guard Self.pollsBriefly(claimed: !needsSetup, longPolling: longPolling) else {
            Log.machine.info("\(why, privacy: .public): the long poll has it")
            return .noData
        }
        let start = Date()
        let work = BackgroundWork(why)
        work.begin()
        defer { work.end() }
        var fetched = BackgroundFetch.noData
        do {
            let got = try await pollBriefly(wait: 5, most: Push.mostInBackground)
            Log.machine.info("\(why, privacy: .public) polled; \(got) transmissions")
            if got > 0 { fetched = .newData }
        } catch {
            Log.machine.error("\(why, privacy: .public) poll failed: \(error.localizedDescription, privacy: .public)")
            fetched = .failed
        }
        await finishPrinting(by: start.addingTimeInterval(25))
        return fetched
    }

    /// A machine claimed before handles existed learns its handle from the
    /// poll's `Facsimile-Handle` header; a changed one replaces the old.
    func learn(handle: String?) {
        guard let handle, var current = config, current.handle != handle else { return }
        current.handle = handle
        do {
            try store.saveConfig(current)
            config = current
            Log.machine.info("Learned handle \(handle, privacy: .public)")
        } catch {
            Log.machine.error("Could not save handle: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func receive(_ data: Data, client: APIClient) async {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let transmission = try? JSONDecoder().decode(Transmission.self, from: data)
        else {
            Log.machine.error("Poll returned JSON that is not a transmission")
            return
        }
        let tid = transmission.id
        Log.machine.info("Transmission \(tid, privacy: .public) ref \(transmission.ref ?? "-", privacy: .public), \(transmission.photos ?? 0) photos")
        // Another poll is receiving it now: that one saves, confirms and prints it.
        guard !receiving.contains(tid) else {
            Log.machine.info("Transmission \(tid, privacy: .public) is being received already")
            return
        }
        receiving.insert(tid)
        defer { receiving.remove(tid) }
        if store.contains(id: tid) {
            // Rendered before but the confirmation was lost: confirm again.
            if (try? await client.confirmPrinted(transmission: tid)) != nil { confirmedReceipt(tid) }
            Log.machine.info("Transmission \(tid, privacy: .public) already saved; confirmed printed again")
            return
        }
        do {
            var kept: [FaxSource.Photo] = []
            for n in 0..<(transmission.photos ?? 0) {
                let (bytes, type) = try await client.photo(transmission: tid, index: n)
                kept.append(FaxSource.Photo(data: bytes, type: type ?? "image/jpeg"))
            }
            // Kept with the fax, so a wider printer draws it again at its own width.
            let source = FaxSource(transmission: raw, photos: kept)
            let photos = source.dataURLs
            // A form the active package does not draw: one manifest check,
            // inside the render's 20 seconds, before it draws plain.
            let started = ContinuousClock.now
            let server = config?.server
            await RendererUpdates.prepare(forHTML: raw["html"] as? String) {
                await RendererUpdates.check(server: server, reason: "unknown form")
            }
            let left = Duration.seconds(20) - (ContinuousClock.now - started)
            let result = try await FaxRenderer.shared.render(transmission: raw, photos: photos, dots: config?.width ?? 384, timeout: left)
            let saved = try store.saveFax(
                id: tid, png: result.png, width: result.bitmap.width, height: result.bitmap.height,
                ref: transmission.ref, from: transmission.from, date: transmission.date, source: source)
            Log.machine.info("Saved \(tid, privacy: .public) as \(saved.width)x\(saved.height) PNG")
            // Saved: it is on the roll and queued to print, once, whatever
            // becomes of the confirmation. One that fails is made again when
            // the server offers the fax again.
            // A MYSELF fax tells nobody (viewed-printed plan, decision 3).
            if raw["self"] as? Bool != true { changeReceipts { $0.receivedFax(tid) } }
            if !printer.receivers.isEmpty { changeJobs { $0.received(tid) } }
            WidgetCenter.shared.reloadAllTimelines()
            arrive(saved)
            printWaiting()
            do {
                try await client.confirmPrinted(transmission: tid)
                Log.machine.info("Confirmed \(tid, privacy: .public) printed")
                confirmedReceipt(tid)
            } catch {
                Log.machine.error("Could not confirm \(tid, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            if config?.reader == true {
                Task { await sendToReader(transmission: raw, photos: photos) }
            }
        } catch {
            let reason = error.localizedDescription
            Log.machine.error("Transmission \(tid, privacy: .public) failed: \(reason, privacy: .public)")
            do {
                try await client.reportFailed(transmission: tid, reason: reason)
                Log.machine.info("Reported \(tid, privacy: .public) failed")
            } catch {
                Log.machine.error("Could not report failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: The roll

    /// Adds a saved fax to the roll and queues its arrival animation.
    func arrive(_ fax: SavedFax) {
        if !faxes.contains(where: { $0.id == fax.id }) { faxes.append(fax) }
        printQueue.append(fax)
        advancePrinting()
        syncActivities()
    }

    func advancePrinting() {
        guard printing == nil, !printQueue.isEmpty else { return }
        printing = printQueue.removeFirst()
    }

    func finishedPrinting() {
        printing = nil
        advancePrinting()
    }

    func reload() {
        faxes = store.listFaxes()
        sent = store.listSent()
        changeJobs { $0.kept(onRoll) }
    }

    /// Every fax a print job may be for: received and sent.
    private var onRoll: Set<String> { Set(faxes.map(\.id) + sent.map(\.id)) }

    /// The print jobs. The first time, what waited in the per-printer queues
    /// of printers that are on; a job the app was killed in the middle of
    /// waits for its printer again.
    private static func loadJobs(store: FaxStore, printer: PrinterService, faxes: [SavedFax], sent: Set<String>) -> PrintJobs {
        let onRoll = Set(faxes.map(\.id)).union(sent)
        if store.hasJobs {
            let jobs = store.loadJobs().recovered().kept(onRoll).released(keeping: Set(printer.receivers.map(\.id)))
            store.saveJobs(jobs)
            return jobs
        }
        let queues = loadQueues(store: store, migrated: printer.migrated, faxes: faxes)
        let jobs = PrintJobs.migrate(queues, printers: printer.printers).kept(onRoll)
        store.saveJobs(jobs)
        return jobs
    }

    /// The queues, or, the first time with the list, the faxes marked
    /// unprinted queued for the printer moved into it.
    private static func loadQueues(store: FaxStore, migrated: PrinterChoice?, faxes: [SavedFax]) -> PrintQueues {
        if store.hasQueues { return store.loadQueues() }
        let old = store.loadUnprinted()
        let ids = faxes.map(\.id).filter(old.contains)
        let queues = PrinterBook.migrate(migrated, unprinted: ids).queues
        store.saveQueues(queues)
        store.saveUnprinted([])
        return queues
    }

    // MARK: Sent

    @ObservationIgnored private var sentTask: Task<Void, Never>?

    /// SENT is showing: reread the store (the share extension writes to it),
    /// draw the faxes not yet drawn, then ask the server how far each got.
    func refreshSent() {
        guard sentTask == nil else { return }
        sentTask = Task { [weak self] in
            guard let self else { return }
            defer { self.sentTask = nil }
            self.sent = self.store.listSent()
            await self.renderSent()
            await self.reportSent()
        }
    }

    /// The fax just sent, coming out of the slot in SENT; nil once it is out.
    private(set) var arriving: String?

    /// Shows the fax just sent, `ref`, once it is drawn: before any other
    /// that waits to be.
    func showSent(ref: String) async {
        let list = store.listSent()
        guard let new = list.last(where: { $0.ref == ref }) else { return }
        arriving = new.id
        sent = list
        await drawSent(new)
        // It could not be drawn: nothing to feed.
        if sent.first(where: { $0.id == new.id })?.isRendered != true { arrived(new.id) }
        refreshSent()
    }

    func arrived(_ id: String) {
        if arriving == id { arriving = nil }
    }

    private func renderSent() async {
        // The one arriving is drawn by `showSent`.
        for fax in sent where !fax.isRendered && fax.id != arriving { await drawSent(fax) }
    }

    private func drawSent(_ fax: SentFax) async {
        guard let html = store.sentHTML(fax) else { return }
        var photos: [String] = []
        for n in 0..<fax.photos {
            guard let data = try? Data(contentsOf: store.sentPhotoURL(fax, index: n)) else { continue }
            photos.append("data:\(fax.photoType(n));base64,\(data.base64EncodedString())")
        }
        do {
            let result = try await FaxRenderer.shared.render(
                transmission: SentStatus.transmission(for: fax, html: html), photos: photos, dots: config?.width ?? 384)
            try result.png.write(to: store.sentImageURL(fax), options: .atomic)
            // Its status may have come while it was drawn.
            var next = sent.first { $0.id == fax.id } ?? fax
            next.width = result.bitmap.width
            next.height = result.bitmap.height
            try store.updateSent(next)
            replaceSent(next)
            Log.machine.info("Drew sent \(fax.id, privacy: .public) as \(next.width ?? 0)x\(next.height ?? 0)")
        } catch {
            Log.machine.error("Could not draw sent \(fax.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func reportSent() async {
        let client = config.flatMap(APIClient.init(config:))
        for fax in sent where !fax.isSettled {
            var next: SentFax?
            if let gone = SentStatus.expired(fax) {
                next = gone
            } else if let client, SentStatus.worthAsking(fax) {
                do {
                    // Every transmission done: only the receipts say more.
                    var got = fax
                    var gone = fax.isDelivered
                    if !gone {
                        if let data = try await client.report(fax: fax.id) {
                            got = SentStatus.applying(report: data, to: fax)
                        } else {
                            gone = true
                        }
                    }
                    if SentStatus.wantsReceipts(got, reportGone: gone), let data = try await client.receipts(fax: fax.id) {
                        got = SentStatus.applying(receipts: data, to: got)
                    }
                    // Gone with no receipt (sent before receipts, or the
                    // receipts' 404): DELIVERED as before.
                    next = gone ? SentStatus.applyingGone(to: got) : got
                } catch {
                    Log.machine.error("Report on \(fax.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            // While the server was asked, the fax may have been drawn or
            // deleted: only what the server said goes on it as it is now.
            guard let next, next != fax, var now = sent.first(where: { $0.id == fax.id }) else { continue }
            now.recipients = next.recipients
            now.checkedAt = next.checkedAt
            try? store.updateSent(now)
            replaceSent(now)
        }
    }

    private func replaceSent(_ fax: SentFax) {
        if let i = sent.firstIndex(where: { $0.id == fax.id }) { sent[i] = fax }
    }

    @ObservationIgnored private var sentImageCache: [String: UIImage] = [:]

    func image(for fax: SentFax) -> UIImage? {
        guard fax.isRendered else { return nil }
        if let cached = sentImageCache[fax.id] { return cached }
        let image = UIImage(contentsOfFile: store.sentImageURL(fax).path)
        sentImageCache[fax.id] = image
        return image
    }

    // MARK: The printer
    // docs/plans/2026-12-19-print-once-nearest.md.

    /// The line under a fax on the roll: where its print job stands.
    func printStatus(_ fax: SavedFax) -> String? { PrintOnce.line(jobs[fax.id]) }
    func printStatus(_ fax: SentFax) -> String? { PrintOnce.line(jobs[fax.id]) }

    /// PRINT in a fax's menu: prints it again, once, on the nearest printer.
    func sendToPrinter(_ fax: SavedFax) {
        guard !printer.receivers.isEmpty else { return }
        changeJobs { $0.again(fax.id) }
        printWaiting()
    }

    /// PRINT in a sent fax's menu: its drawn sheet, once, on the nearest
    /// printer, through the same jobs (print-and-delete plan, decision 1).
    func sendToPrinter(_ fax: SentFax) {
        guard !printer.receivers.isEmpty, fax.isRendered else { return }
        changeJobs { $0.again(fax.id) }
        printWaiting()
    }

    /// What PRINT shows under it: the printer the fax would go to now.
    var printTarget: String {
        let id = PrintOnce.target(available: availablePrinters(), receivers: printer.receivers.map(\.id))
        return id.flatMap { printer.printer($0)?.displayName.uppercased() } ?? "NEAREST PRINTER"
    }

    /// Whether a fax's menu offers PRINT TO.
    var offersPrintTo: Bool { PrintOnce.offersChoice(printers: printer.printers.count, receivers: printer.receivers.count) }

    /// PRINT TO in a fax's menu: once, on that printer alone, on or off
    /// (docs/plans/2026-12-29-print-to-menu.md). How it ends is the line under the fax.
    func sendToPrinter(_ fax: SavedFax, on id: UUID) {
        printChosen(.received(fax), on: id)
    }

    func sendToPrinter(_ fax: SentFax, on id: UUID) {
        guard fax.isRendered else { return }
        printChosen(.sent(fax), on: id)
    }

    /// Prints on the one printer; what still waits for it is tried again
    /// after 5 s and 15 s, then when the printer is next ready.
    private func printChosen(_ fax: Printable, on id: UUID) {
        Task {
            try? await printOnly(fax, on: id)
            for tries in 1...2 {
                guard let job = jobs[fax.id], job.state == .waiting, job.chosen == true else { return }
                try? await Task.sleep(for: .seconds(PrintOnce.retryDelay(tries: tries)))
                printWaiting()
            }
        }
    }

    /// Whether a fax's print job is on a printer now: no DELETE then.
    func isPrintingJob(_ id: String) -> Bool { jobs[id]?.state == .printing }

    /// A fax a print job is for.
    private enum Printable {
        case received(SavedFax)
        case sent(SentFax)

        var id: String {
            switch self {
            case .received(let f): f.id
            case .sent(let f): f.id
            }
        }
    }

    /// The order waiting faxes print in: received, then sent, oldest first.
    private var printOrder: [String] { faxes.map(\.id) + sent.map(\.id) }

    private func printable(_ id: String) -> Printable? {
        if let f = faxes.first(where: { $0.id == id }) { return .received(f) }
        if let f = sent.first(where: { $0.id == id }) { return .sent(f) }
        return nil
    }

    /// The printers a fax can go to now, nearest first: those that print
    /// faxes, are ready (or printing), and did not just fail.
    private func availablePrinters(now: Date = Date()) -> [UUID] {
        let last = jobs.lastPrinted
        return PrintOnce.nearest(printer.receivers.compactMap { p in
            let status = printer.status(of: p.id)
            guard status == .ready || status == .printing, (avoid[p.id] ?? .distantPast) <= now else { return nil }
            return PrintOnce.Candidate(id: p.id, link: p.isNetwork ? .network : .bluetooth, connected: true,
                                       rssi: printer.rssi[p.id], isDefault: printer.isDefault(p.id), lastPrinted: last[p.id])
        })
    }

    /// Gives every waiting fax to its printer: the nearest available, or
    /// the one it is held for. Safe to call at any time and from anywhere:
    /// a fax is claimed once, and a printer prints one after another.
    func printWaiting() {
        guard jobs.waitingCount > 0 else { return }
        let available = availablePrinters()
        let order = printOrder
        for id in available where !draining.contains(id) {
            if PrintOnce.next(for: id, faxes: order, jobs: jobs, available: available) != nil { drain(id) }
        }
        // A network printer has no standing connection: with nothing nearer,
        // ask it now, and it takes what waits once it answers. One a fax is
        // held for is asked whatever else is near.
        let now = Date()
        for p in printer.receivers where p.isNetwork && (avoid[p.id] ?? .distantPast) <= now && (available.isEmpty || jobs.holds(p.id)) {
            switch printer.status(of: p.id) {
            case .connecting, .printing, .ready: continue
            default: printer.checkNetwork(p.id)
            }
        }
    }

    /// Prints what goes to one printer, oldest first, until nothing does or
    /// a job fails.
    private func drain(_ id: UUID) {
        draining.insert(id)
        let name = printer.printer(id)?.displayName ?? "PRINTER"
        let work = BackgroundWork("Print on \(name)")
        work.begin()
        Task {
            var failed: PrintJob?
            while failed == nil, let fax = nextFax(for: id), let claimed = jobs.claim(fax.id, on: id, name: name) {
                changeJobs { _ in claimed }
                await printClaimed(fax, on: id)
                if let job = jobs[fax.id], job.state == .waiting { failed = job }
            }
            draining.remove(id)
            work.end()
            guard let failed else { return }
            // This printer is passed over until it is ready again or the
            // retry time comes; another takes what is free now.
            let wait = PrintOnce.retryDelay(tries: failed.tries)
            avoid[id] = Date().addingTimeInterval(wait)
            printWaiting()
            // The first retries run in the background too; later ones only
            // while the app runs.
            let retry = wait <= 15 ? BackgroundWork("Print retry") : nil
            retry?.begin()
            try? await Task.sleep(for: .seconds(wait + 0.1))
            printWaiting()
            retry?.end()
        }
    }

    private func nextFax(for id: UUID) -> Printable? {
        guard printer.receivers.contains(where: { $0.id == id }) else { return nil }
        let next = PrintOnce.next(for: id, faxes: printOrder, jobs: jobs, available: availablePrinters())
        return next.flatMap(printable)
    }

    /// Sends a claimed fax to its printer and records how it ended.
    private func printClaimed(_ fax: Printable, on id: UUID) async {
        let name = printer.printer(id)?.name ?? "-"
        guard let rows = await printRows(fax, on: id) else {
            Log.machine.error("\(fax.id, privacy: .public) did not print on \(name, privacy: .public): \(PrinterError.badImage.localizedDescription, privacy: .public)")
            changeJobs { $0.settle(fax.id, sent: .nothing, error: PrintOnce.reason(PrinterError.badImage), permanent: true) }
            return
        }
        do {
            try await printer.print(rows, on: id)
            Log.machine.info("Printed \(fax.id, privacy: .public) on \(name, privacy: .public)")
            changeJobs { $0.settle(fax.id, sent: .all, error: nil) }
            if case .received(let f) = fax { await dismissNotifications(for: f) }
        } catch {
            let sent = printer.sent[id] ?? .nothing
            Log.machine.error("\(fax.id, privacy: .public) did not print on \(name, privacy: .public), \(sent.rawValue, privacy: .public) sent: \(error.localizedDescription, privacy: .public)")
            changeJobs { $0.settle(fax.id, sent: sent, error: PrintOnce.reason(error)) }
            // Held for a printer turned off or removed meanwhile: free.
            releaseJobs()
        }
    }

    /// A fax's rows for one printer, drawn at its width (`PrintWidth`).
    private func printRows(_ fax: SavedFax, on id: UUID) async -> PrintRows? {
        let dots = printer.printer(id)?.printDots ?? PrintRows.dots
        return await PrintWidth.rows(for: fax, dots: dots, store: store)
    }

    private func printRows(_ fax: Printable, on id: UUID) async -> PrintRows? {
        switch fax {
        case .received(let f): return await printRows(f, on: id)
        case .sent(let f):
            let dots = printer.printer(id)?.printDots ?? PrintRows.dots
            return await PrintWidth.rows(for: f, dots: dots, store: store)
        }
    }

    /// A printer has connected and answered: it takes what waits. Out of
    /// the app's long poll the server is polled too, briefly, under
    /// background time, so a fax still there prints as well.
    func printerReady(_ id: UUID) {
        // A Bluetooth printer that reconnects is new again; a network
        // printer answers because it was asked, and keeps its retry time.
        if printer.printer(id)?.isNetwork != true { avoid[id] = nil }
        printWaiting()
        guard Self.pollsBriefly(claimed: !needsSetup, longPolling: longPolling), connectPoll == nil else { return }
        let work = BackgroundWork("Poll on connect")
        work.begin()
        connectPoll = Task {
            defer { work.end() }
            do {
                let got = try await pollBriefly(wait: 0, most: Push.mostOnConnect)
                Log.machine.info("Polled on connect; \(got) transmissions")
            } catch {
                Log.machine.error("Poll on connect failed: \(error.localizedDescription, privacy: .public)")
            }
            connectPoll = nil
            printWaiting()
        }
    }

    /// In a background refresh, after the poll: waits, until `deadline`,
    /// for the printers to connect and take what waits. What does not print
    /// in time prints when a printer is next ready.
    func finishPrinting(by deadline: Date) async {
        guard !printer.receivers.isEmpty else { return }
        printWaiting()
        while Date() < deadline, printer.receivers.contains(where: { p in
            Self.keepsWaiting(status: printer.status(of: p.id),
                              busy: draining.contains(p.id) || connectPoll != nil,
                              unprinted: jobs.waitingCount > 0)
        }) {
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.machine.info("Background printing done; \(self.jobs.waitingCount) waiting")
    }

    /// Whether a background refresh should keep waiting on a printer: while
    /// a job is going, while it is connecting, and, with faxes left to print,
    /// while its standing connect may yet complete (waiting, or failed and
    /// about to try again). Ready and idle, or nothing left, it is done.
    nonisolated static func keepsWaiting(status: PrinterService.Status, busy: Bool, unprinted: Bool) -> Bool {
        if busy { return true }
        switch status {
        case .connecting, .printing: return true
        case .waiting, .failed: return unprinted
        case .idle, .ready: return false
        }
    }

    private func changeJobs(_ change: (PrintJobs) -> PrintJobs) {
        let next = change(jobs)
        guard next != jobs else { return }
        let printed = ReceiptOutbox.newlyPrinted(from: jobs, to: next)
        jobs = next
        store.saveJobs(next)
        syncActivities()
        if !printed.isEmpty {
            changeReceipts { o in printed.reduce(o) { $0.record($1, .printed, enabled: receiptsOn) } }
            sendReceipts()
        }
    }

    // MARK: Receipts

    private func changeReceipts(_ change: (ReceiptOutbox) -> ReceiptOutbox) {
        let next = change(outbox)
        guard next != outbox else { return }
        outbox = next
        store.saveReceipts(next)
    }

    private func confirmedReceipt(_ tid: String) {
        changeReceipts { $0.confirmed(tid) }
        sendReceipts()
    }

    /// The RECEIPTS setting (viewed-printed plan, decision 9). Off, what
    /// waits is dropped and nothing more is recorded.
    func setReceipts(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: ReceiptsSetting.key)
        receiptsOn = on
        if !on { changeReceipts { $0.cleared() } }
    }

    /// The roll drew a received fax's sheet on screen, or scrolled it off.
    func sheet(_ id: String, onScreen shown: Bool) {
        if shown { onScreen.insert(id) } else { onScreen.remove(id) }
        updateViewing()
    }

    /// The app came to the front or left it. In front, what waits is sent.
    func setActive(_ active: Bool) {
        isActive = active
        updateViewing()
        if active {
            Task { await refreshNotifications() }
            changeReceipts { $0.pruned() }
            sendReceipts()
            changeDeletes { $0.pruned() }
            sendDeletes()
        }
    }

    /// A sheet on screen with the app active for a second is VIEWED
    /// (decision 3).
    private func updateViewing() {
        let watching = isActive ? onScreen : []
        for (id, task) in viewing where !watching.contains(id) {
            task.cancel()
            viewing[id] = nil
        }
        for id in watching where viewing[id] == nil {
            viewing[id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.viewing[id] = nil
                self.viewed(id)
            }
        }
    }

    private func viewed(_ id: String) {
        guard isActive, onScreen.contains(id) else { return }
        let before = outbox
        changeReceipts { $0.record(id, .viewed, enabled: receiptsOn) }
        if outbox != before { sendReceipts() }
    }

    /// Sends what waits, one at a time. A `204` or `404` is done; anything
    /// else waits for the next time.
    func sendReceipts() {
        guard receiptTask == nil, !outbox.sendable.isEmpty, let client = config.flatMap(APIClient.init(config:)) else { return }
        receiptTask = Task { [weak self] in
            guard let self else { return }
            defer { self.receiptTask = nil }
            var failed: Set<ReceiptOutbox.Report> = []
            while let report = self.outbox.sendable.first(where: { !failed.contains($0) }) {
                guard self.receiptsOn else { break }
                do {
                    let kept = try await client.postReceipt(transmission: report.transmission, event: report.event.rawValue)
                    Log.machine.info("Receipt \(report.event.rawValue, privacy: .public) for \(report.transmission, privacy: .public): \(kept ? "recorded" : "none", privacy: .public)")
                    self.changeReceipts { $0.answered(report) }
                } catch {
                    Log.machine.error("Receipt for \(report.transmission, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    failed.insert(report)
                }
            }
        }
    }

    #if DEBUG
    func debugReceipts() -> ReceiptOutbox { outbox }
    #endif

    // MARK: Deleting
    // docs/plans/2026-12-21-print-and-delete.md.

    /// DELETE on RECEIVED: the fax and its image go from the phone, with a
    /// print job waiting for it and a receipt not yet sent. The server has
    /// nothing of it left (decision 4). Not while it is printing.
    func delete(_ fax: SavedFax) {
        guard !isPrintingJob(fax.id), printing?.id != fax.id else { return }
        changeJobs { $0.deleted(fax.id) }
        changeReceipts { $0.deleted(fax.id) }
        store.removeFax(id: fax.id)
        faxes.removeAll { $0.id == fax.id }
        printQueue.removeAll { $0.id == fax.id }
        imageCache[fax.id] = nil
        forgetHD(fax.id)
        onScreen.remove(fax.id)
        updateViewing()
        WidgetCenter.shared.reloadAllTimelines()
        Log.machine.info("Deleted \(fax.id, privacy: .public)")
    }

    /// DELETE on SENT: the record, HTML, JPEGs and PNG go from the phone and
    /// a print job waiting for it is dropped. A fax the server may still
    /// hold, or hold receipts for, is deleted there too, now or when the
    /// server next answers (decisions 5 and 7).
    func delete(_ fax: SentFax) {
        guard !isPrintingJob(fax.id) else { return }
        changeJobs { $0.deleted(fax.id) }
        store.removeSent(fax)
        sent.removeAll { $0.id == fax.id }
        sentImageCache[fax.id] = nil
        forgetHD("sent-\(fax.id)")
        changeDeletes { $0.deleting(fax) }
        Log.machine.info("Deleted sent \(fax.id, privacy: .public); server delete \(self.deletes.pending.contains { $0.id == fax.id } ? "queued" : "not needed", privacy: .public)")
        sendDeletes()
    }

    private func changeDeletes(_ change: (SentDeletes) -> SentDeletes) {
        let next = change(deletes)
        guard next != deletes else { return }
        deletes = next
        store.saveSentDeletes(next)
    }

    /// Makes the server deletes that wait, one at a time. A `200` or `404`
    /// is done; anything else waits for the next time.
    func sendDeletes() {
        guard deleteTask == nil, !deletes.pending.isEmpty, let client = config.flatMap(APIClient.init(config:)) else { return }
        deleteTask = Task { [weak self] in
            guard let self else { return }
            defer { self.deleteTask = nil }
            self.changeDeletes { $0.pruned() }
            var failed: Set<String> = []
            while let next = self.deletes.pending.first(where: { !failed.contains($0.id) }) {
                do {
                    let found = try await client.deleteFax(id: next.id)
                    Log.machine.info("Server delete of \(next.id, privacy: .public): \(found ? "deleted" : "gone", privacy: .public)")
                    self.changeDeletes { $0.answered(next.id) }
                } catch {
                    Log.machine.error("Server delete of \(next.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    failed.insert(next.id)
                }
            }
        }
    }

    #if DEBUG
    func debugSentDeletes() -> SentDeletes { deletes }
    #endif

    /// Ends stale print activities with no open job (live-activities plan,
    /// decision 5), and syncs the rest.
    func endStaleActivities() {
        LiveActivities.shared.endStale(jobs: jobs, faxes: faxes)
        syncActivities()
    }

    /// The print Live Activities follow the jobs (live-activities plan,
    /// decision 2).
    func syncActivities() {
        // A sent fax printing shows as TO its first recipient.
        let sentTo = Dictionary(sent.map { ($0.id, $0.recipients.first?.display ?? "") }, uniquingKeysWith: { a, _ in a })
        let sentFaxes = sent.compactMap { f in
            f.isRendered ? SavedFax(id: f.id, ref: f.ref, from: nil, date: nil, width: f.width ?? 0, height: f.height ?? 0,
                                    receivedAt: f.sentAt, file: "") : nil
        }
        LiveActivities.shared.syncPrints(jobs: jobs, faxes: faxes + sentFaxes) { fax in
            if let fax, let to = sentTo[fax.id] { return to.isEmpty ? "" : FaxActivity.to(to) }
            return FaxActivity.from(name: fax?.from?.name, number: fax?.from?.number)
        }
    }

    private func releaseJobs() {
        changeJobs { $0.released(keeping: Set(printer.receivers.map(\.id))) }
    }

    #if DEBUG
    /// Debug builds: print jobs made up for screens.
    func debugSetJobs(_ jobs: PrintJobs) { changeJobs { _ in jobs } }
    #endif

    /// Removes a printer; what was held for it goes to another.
    func removePrinter(_ id: UUID) {
        printer.remove(id)
        avoid[id] = nil
        releaseJobs()
        printWaiting()
    }

    /// Turns a printer on or off; off frees what was held for it.
    func setPrinterEnabled(_ id: UUID, _ on: Bool) {
        printer.setEnabled(id, on)
        if !on { releaseJobs() }
        printWaiting()
    }

    // MARK: MYSELF

    /// Prints a fax drawn on this phone for MYSELF on one printer only, on
    /// or off; a nearby printer is added, off, first. Its job is claimed for
    /// that printer alone, never the nearest, so a printer that prints faxes
    /// and does not print it now prints it on its next connect; one that is
    /// off keeps nothing waiting.
    func printSelf(_ fax: SavedFax, on device: MyselfDevice) async throws {
        let id: UUID
        switch device {
        case .onScreen, .machine: return
        case .printer(let p): id = p.id
        case .nearby(let n): id = try await printer.addNearby(n)
        }
        try await printOnly(.received(fax), on: id)
    }

    /// Prints a fax on one printer only, on or off: PRINT TO and MYSELF.
    /// Returns at once when the fax is printing already.
    private func printOnly(_ fax: Printable, on id: UUID) async throws {
        guard let choice = printer.printer(id) else { throw PrinterError.notChosen }
        guard let claimed = jobs.claimOnly(fax.id, on: id, name: choice.displayName) else { return }
        let work = BackgroundWork("Print \(fax.id) on one printer")
        work.begin()
        defer { work.end() }
        changeJobs { _ in claimed }
        guard let rows = await printRows(fax, on: id) else {
            changeJobs { $0.settle(fax.id, sent: .nothing, error: PrintOnce.reason(PrinterError.badImage), permanent: true) }
            throw PrinterError.badImage
        }
        do {
            try await printer.printOnce(rows, on: id)
            Log.machine.info("Printed \(fax.id, privacy: .public) on \(choice.name, privacy: .public), chosen")
            changeJobs { $0.settle(fax.id, sent: .all, error: nil) }
            if case .received(let f) = fax { await dismissNotifications(for: f) }
        } catch {
            let sent = printer.sent[id] ?? .nothing
            Log.machine.error("\(fax.id, privacy: .public) did not print on \(choice.name, privacy: .public), chosen, \(sent.rawValue, privacy: .public) sent: \(error.localizedDescription, privacy: .public)")
            let keep = printer.receivers.contains { $0.id == id }
            changeJobs { $0.settleOnly(fax.id, sent: sent, error: PrintOnce.reason(error), keep: keep) }
            throw error
        }
    }

    /// Prints what the share extension drew for a printer of this phone
    /// (`PendingPrint`), once, when the app opens. A fax or printer gone
    /// since is skipped.
    func printPending() {
        let list = store.takePendingPrints()
        guard !list.isEmpty else { return }
        reload()
        Log.machine.info("\(list.count) MYSELF prints from the share extension")
        for job in list {
            guard let fax = faxes.first(where: { $0.id == job.fax }), let p = printer.printer(job.printer) else { continue }
            Task { try? await printSelf(fax, on: .printer(p.local)) }
        }
    }

    // MARK: The e-reader

    /// Renders a fax again at the reader's width and uploads its page. A
    /// failure is logged; the fax has printed either way.
    private func sendToReader(transmission raw: [String: Any], photos: [String]) async {
        do {
            let result = try await FaxRenderer.shared.render(transmission: raw, photos: photos, dots: ReaderPage.width)
            try await uploadReaderPage(ReaderPage.compose(result.bitmap))
        } catch {
            Log.machine.error("Reader page not sent: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The newest saved fax as the reader's page, scaled from its print.
    func sendNewestToReader() async throws {
        guard let fax = faxes.max(by: { $0.receivedAt < $1.receivedAt }),
              let image = UIImage(contentsOfFile: store.imageURL(for: fax).path)?.cgImage,
              let bitmap = Threshold.bitmap(from: image, width: image.width, height: image.height)
        else { return }
        try await uploadReaderPage(ReaderPage.compose(bitmap))
    }

    private func uploadReaderPage(_ page: Threshold.Bitmap) async throws {
        guard let config, let id = config.machineID, let client = APIClient(config: config) else { return }
        do {
            try await client.putReaderScreen(machineID: id, bmp: ReaderPage.bmp(page))
            Log.machine.info("Sent the reader its page")
        } catch let error as APIError where error.status == 404 && error.message == "no-reader" {
            setReader(false)
            throw error
        }
    }

    /// Pairs the reader showing `code` (reader-pairing plan): the server
    /// gives that reader its token on its next poll. Then the newest fax is
    /// its first page.
    func pairReader(_ code: ReaderCode) async throws {
        guard let config, let id = config.machineID, let client = APIClient(config: config) else {
            throw ReaderFailure.message("CLAIM A NUMBER FIRST.")
        }
        do {
            try await client.pairReader(machineID: id, code: code.display)
        } catch let error as APIError where error.status == 404 {
            throw ReaderFailure.message("NO READER IS SHOWING \(code.display). CHECK THE CODE ON ITS SCREEN.")
        } catch let error as APIError where error.status == 410 {
            throw ReaderFailure.message("\(code.display) HAS EXPIRED. OPEN FACSIMILE ON THE READER AGAIN FOR A NEW CODE.")
        }
        Log.machine.info("Paired a reader")
        setReader(true)
        try? await sendNewestToReader()
    }

    func removeReader() async throws {
        if let config, let id = config.machineID, let client = APIClient(config: config) {
            try await client.removeReader(machineID: id)
        }
        setReader(false)
    }

    private func setReader(_ on: Bool) {
        guard var current = config else { return }
        current.reader = on ? true : nil
        do {
            try store.saveConfig(current)
            config = current
        } catch {
            Log.machine.error("Could not save the reader: \(error.localizedDescription, privacy: .public)")
        }
    }

    @ObservationIgnored private var imageCache: [String: UIImage] = [:]

    func image(for fax: SavedFax) -> UIImage? {
        if let cached = imageCache[fax.id] { return cached }
        let image = UIImage(contentsOfFile: store.imageURL(for: fax).path)
        imageCache[fax.id] = image
        return image
    }

    // MARK: HD PREVIEWS

    /// HD PREVIEWS: the roll and the FAX sheet at 576 dots, not 384 (`PreviewDots`).
    private(set) var hdPreviews: Bool
    /// The faxes on the roll drawn in HD, by ID; a sent fax's is `sent-` and its ID.
    private(set) var hdImages: [String: UIImage] = [:]
    /// Asked for once: being drawn, drawn, or with no HD drawing to be had.
    @ObservationIgnored private var hdAsked: Set<String> = []

    func setHDPreviews(_ on: Bool) {
        store.saveHDPreviews(on)
        hdPreviews = on
        hdImages = [:]
        hdAsked = []
    }

    /// Draws a fax on the roll in HD, as a 576-dot printer prints it, and
    /// shows it once drawn. One whose source was not kept stays in SD.
    func showHD(_ fax: SavedFax) {
        showHD(fax.id) { [store] in await PrintWidth.rows(for: fax, dots: PreviewDots.hd, store: store) }
    }

    func showHD(_ fax: SentFax) {
        guard fax.isRendered else { return }
        showHD("sent-\(fax.id)") { [store] in await PrintWidth.rows(for: fax, dots: PreviewDots.hd, store: store) }
    }

    private func forgetHD(_ key: String) {
        hdImages[key] = nil
        hdAsked.remove(key)
    }

    private func showHD(_ key: String, rows: @escaping @MainActor () async -> PrintRows?) {
        guard hdPreviews, hdAsked.insert(key).inserted else { return }
        Task { [weak self] in
            guard let rows = await rows(), rows.width == PreviewDots.hd,
                  let image = Threshold.cgImage(rows.bitmap) else { return }
            // Turned off, or deleted, while it was drawn.
            guard let self, self.hdPreviews, self.hdAsked.contains(key) else { return }
            self.hdImages[key] = UIImage(cgImage: image)
        }
    }
}
