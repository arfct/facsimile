import Foundation
import UIKit
import WidgetKit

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
    /// What each printer has yet to print; printed, oldest first, when it connects.
    private(set) var queues = PrintQueues()
    /// Faxes on their way to a printer now, by printer.
    private(set) var sending: [UUID: Set<String>] = [:]
    @ObservationIgnored private var catchingUp: Set<UUID> = []

    private var pollTask: Task<Void, Never>?
    /// The short poll going now (`pollBriefly`), which others wait on.
    @ObservationIgnored private var briefPoll: Task<Int, Error>?
    /// The poll on a printer connect, and the printers that wait for it
    /// before printing what is unprinted (push plan, decision 11).
    @ObservationIgnored private var connectPoll: Task<Void, Never>?
    @ObservationIgnored private var holding: Set<UUID> = []
    /// This install's APNs token in hex, once iOS has given it.
    @ObservationIgnored var deviceToken: String?

    init(store: FaxStore = .shared, printer: PrinterService = PrinterService()) {
        self.store = store
        self.printer = printer
        self.config = store.loadConfig()
        self.faxes = store.listFaxes()
        self.sent = store.listSent()
        self.queues = Self.loadQueues(store: store, migrated: printer.migrated, faxes: faxes)
        printer.onReady = { [weak self] id in self?.printerReady(id) }
        printer.onListChange = { [store] list in store.saveLocalPrinters(list.map(\.local)) }
        store.saveLocalPrinters(printer.printers.map(\.local))
        printer.start()
    }

    var needsSetup: Bool { config?.isRegistered != true }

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
            Log.machine.error("Account not read: \(String(describing: AccountFailure.from(error)), privacy: .public)")
        }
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
        let (data, handle) = try await client.poll(machineID: id, wait: wait)
        learn(handle: handle)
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
        if store.contains(id: tid) {
            // Rendered before but the confirmation was lost: confirm again.
            try? await client.confirmPrinted(transmission: tid)
            Log.machine.info("Transmission \(tid, privacy: .public) already saved; confirmed printed again")
            return
        }
        do {
            var photos: [String] = []
            for n in 0..<(transmission.photos ?? 0) {
                let (bytes, type) = try await client.photo(transmission: tid, index: n)
                photos.append("data:\(type ?? "image/jpeg");base64,\(bytes.base64EncodedString())")
            }
            let result = try await FaxRenderer.shared.render(transmission: raw, photos: photos, dots: config?.width ?? 384)
            let saved = try store.saveFax(
                id: tid, png: result.png, width: result.bitmap.width, height: result.bitmap.height,
                ref: transmission.ref, from: transmission.from, date: transmission.date)
            Log.machine.info("Saved \(tid, privacy: .public) as \(saved.width)x\(saved.height) PNG")
            try await client.confirmPrinted(transmission: tid)
            Log.machine.info("Confirmed \(tid, privacy: .public) printed")
            WidgetCenter.shared.reloadAllTimelines()
            arrive(saved)
            sendToPrinter(saved)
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
        queues = store.loadQueues()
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

    private func renderSent() async {
        for fax in sent where !fax.isRendered {
            guard let html = store.sentHTML(fax) else { continue }
            var photos: [String] = []
            for n in 0..<fax.photos {
                guard let data = try? Data(contentsOf: store.sentPhotoURL(fax, index: n)) else { continue }
                photos.append("data:image/jpeg;base64,\(data.base64EncodedString())")
            }
            do {
                let result = try await FaxRenderer.shared.render(
                    transmission: SentStatus.transmission(for: fax, html: html), photos: photos, dots: config?.width ?? 384)
                try result.png.write(to: store.sentImageURL(fax), options: .atomic)
                var next = fax
                next.width = result.bitmap.width
                next.height = result.bitmap.height
                try store.updateSent(next)
                replaceSent(next)
                Log.machine.info("Drew sent \(fax.id, privacy: .public) as \(next.width ?? 0)x\(next.height ?? 0)")
            } catch {
                Log.machine.error("Could not draw sent \(fax.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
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
                    if let data = try await client.report(fax: fax.id) {
                        next = SentStatus.applying(report: data, to: fax)
                    } else {
                        next = SentStatus.applyingGone(to: fax)
                    }
                } catch {
                    Log.machine.error("Report on \(fax.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            guard let next, next != fax else { continue }
            try? store.updateSent(next)
            replaceSent(next)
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

    /// Faxes some printer that is on has yet to print.
    var unprinted: Set<String> { queues.unprinted(printers: printer.printers) }

    private func isSending(_ id: String) -> Bool { sending.values.contains { $0.contains(id) } }

    /// True when the roll should show this fax as not printed.
    func isUnprinted(_ fax: SavedFax) -> Bool {
        unprinted.contains(fax.id) && !isSending(fax.id)
    }

    /// Prints a fax on the default machine and every printer that is on,
    /// each on its own (the default printer is always on). The fax
    /// waits in a printer's queue until that printer's paper has it, so one
    /// that does not print (or is cut off by the app being suspended) prints
    /// when that printer next connects.
    func sendToPrinter(_ fax: SavedFax) {
        let on = printer.receivers
        guard !on.isEmpty else { return }
        changeQueues { $0.add(fax.id, to: on) }
        // A printer waiting on its connect poll prints it with the rest, oldest first.
        for p in on where sending[p.id]?.contains(fax.id) != true && !holding.contains(p.id) {
            sending[p.id, default: []].insert(fax.id)
            Task { await printClaimed(fax, on: p.id) }
        }
    }

    /// Prints a fax on a printer; nil when it is on its way there already.
    private func printOnPaper(_ fax: SavedFax, on id: UUID) async -> Bool? {
        guard printer.printer(id)?.enabled == true, sending[id]?.contains(fax.id) != true else { return nil }
        sending[id, default: []].insert(fax.id)
        return await printClaimed(fax, on: id)
    }

    /// Prints a fax already in `sending`, with background time to finish.
    @discardableResult
    private func printClaimed(_ fax: SavedFax, on id: UUID) async -> Bool {
        let work = BackgroundWork("Print \(fax.id)")
        work.begin()
        defer {
            sending[id]?.remove(fax.id)
            work.end()
        }
        let name = printer.printer(id)?.name ?? "-"
        guard let rows = PrintRows(contentsOf: store.imageURL(for: fax)) else {
            Log.machine.error("\(fax.id, privacy: .public) did not print on \(name, privacy: .public): \(PrinterError.badImage.localizedDescription, privacy: .public)")
            return false
        }
        for (attempt, wait) in Self.printRetries.enumerated() {
            if let wait {
                try? await Task.sleep(for: .seconds(wait))
                // Taken off the queue, turned off or removed meanwhile.
                guard queues.of(id).contains(fax.id), printer.printer(id)?.enabled == true else { return false }
            }
            do {
                try await printer.print(rows, on: id)
                Log.machine.info("Printed \(fax.id, privacy: .public) on \(name, privacy: .public)")
                changeQueues { $0.done(fax.id, on: id) }
                await dismissNotifications(for: fax)
                return true
            } catch {
                Log.machine.error("\(fax.id, privacy: .public) did not print on \(name, privacy: .public), try \(attempt + 1): \(error.localizedDescription, privacy: .public)")
                if !Self.retriesPrint(after: error) { return false }
            }
        }
        return false
    }

    /// A fax that does not print is tried again 5 s and then 15 s later
    /// while the app runs; after that it waits in the queue for the printer's
    /// next connect, as before.
    nonisolated static let printRetries: [Double?] = [nil, 5, 15]

    /// A printer that was not chosen, or an image that cannot be read, fails
    /// the same way every time.
    nonisolated static func retriesPrint(after error: Error) -> Bool {
        switch error as? PrinterError {
        case .notChosen?, .badImage?, .notAnAddress?, .localNetworkDenied?: false
        default: true
        }
    }

    /// A printer has connected and answered. Out of the app's long poll,
    /// the server is polled first, briefly, so a fax still there prints
    /// with those already here; the printer waits for that poll, under
    /// background time.
    func printerReady(_ id: UUID) {
        guard Self.pollsBriefly(claimed: !needsSetup, longPolling: longPolling) else {
            printUnprinted(on: id)
            return
        }
        holding.insert(id)
        guard connectPoll == nil else { return }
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
            let ready = holding
            holding = []
            connectPoll = nil
            for p in ready { printUnprinted(on: p) }
        }
    }

    /// Every fax waiting for a printer, oldest first, stopping at the first
    /// that fails. Called when that printer connects, in the background too.
    func printUnprinted(on id: UUID) {
        guard !catchingUp.contains(id) else { return }
        catchingUp.insert(id)
        let work = BackgroundWork("Print unprinted")
        work.begin()
        let list = Self.toPrint(faxes: faxes, unprinted: Set(queues.of(id)), sending: sending[id] ?? [])
        if !list.isEmpty { Log.machine.info("Printing \(list.count) unprinted on \(self.printer.printer(id)?.name ?? "-", privacy: .public)") }
        Task {
            defer {
                catchingUp.remove(id)
                work.end()
            }
            for fax in list {
                // Printed meanwhile, or another job has it.
                guard queues.of(id).contains(fax.id), let printed = await printOnPaper(fax, on: id) else { continue }
                if !printed { break }
            }
        }
    }

    /// The faxes to print when a printer connects, oldest first, leaving out
    /// those on their way to it already.
    nonisolated static func toPrint(faxes: [SavedFax], unprinted: Set<String>, sending: Set<String>) -> [SavedFax] {
        faxes.filter { unprinted.contains($0.id) && !sending.contains($0.id) }
    }

    /// In a background refresh, after the poll: waits, until `deadline`, for
    /// each printer that is on to connect and take what waits for it. What
    /// does not print in time waits for that printer's next connect.
    func finishPrinting(by deadline: Date) async {
        guard printer.hasEnabled else { return }
        // A network printer has no standing connection: ask it now, and its
        // unprinted faxes go once it answers.
        printer.checkNetworkPrinters()
        while Date() < deadline, printer.enabled.contains(where: { p in
            Self.keepsWaiting(status: printer.status(of: p.id),
                              busy: catchingUp.contains(p.id) || holding.contains(p.id) || !(sending[p.id] ?? []).isEmpty,
                              unprinted: !queues.of(p.id).isEmpty)
        }) {
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.machine.info("Background printing done; \(self.queues.count(printers: self.printer.printers)) waiting")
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

    private func changeQueues(_ change: (PrintQueues) -> PrintQueues) {
        queues = change(queues)
        store.saveQueues(queues)
    }

    /// Queues a fax for every printer that is on, or takes it off every queue.
    func mark(_ id: String, unprinted on: Bool) {
        changeQueues { q in
            on ? q.add(id, to: printer.printers) : printer.printers.reduce(q) { $0.done(id, on: $1.id) }
        }
    }

    /// Removes a printer and what waits for it.
    func removePrinter(_ id: UUID) {
        printer.remove(id)
        sending[id] = nil
        changeQueues { $0.drop(id) }
    }

    /// Turns a printer on or off; off drops what waits for it.
    func setPrinterEnabled(_ id: UUID, _ on: Bool) {
        printer.setEnabled(id, on)
        if !on { changeQueues { $0.drop(id) } }
    }

    // MARK: MYSELF

    /// Prints a fax drawn on this phone for MYSELF on one printer only, on
    /// or off; a nearby printer is added, off, first. It is queued for that
    /// printer alone, so a printer that is on and does not print it now
    /// prints it on its next connect; one that is off keeps nothing waiting.
    func printSelf(_ fax: SavedFax, on device: MyselfDevice) async throws {
        let id: UUID
        switch device {
        case .onScreen, .machine: return
        case .printer(let p): id = p.id
        case .nearby(let n): id = try await printer.addNearby(n)
        }
        guard printer.printer(id) != nil else { throw PrinterError.notChosen }
        guard let rows = PrintRows(contentsOf: store.imageURL(for: fax)) else { throw PrinterError.badImage }
        let work = BackgroundWork("Print \(fax.id) for MYSELF")
        work.begin()
        changeQueues { $0.add(fax.id, to: id) }
        sending[id, default: []].insert(fax.id)
        defer {
            sending[id]?.remove(fax.id)
            work.end()
        }
        do {
            try await printer.printOnce(rows, on: id)
            Log.machine.info("Printed \(fax.id, privacy: .public) for MYSELF on \(self.printer.printer(id)?.name ?? "-", privacy: .public)")
            changeQueues { $0.done(fax.id, on: id) }
        } catch {
            Log.machine.error("\(fax.id, privacy: .public) did not print for MYSELF: \(error.localizedDescription, privacy: .public)")
            if printer.printer(id)?.enabled != true { changeQueues { $0.done(fax.id, on: id) } }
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
}
