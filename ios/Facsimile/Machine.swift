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

    /// The receipt printer, when one is set up.
    let printer: PrinterService
    /// Faxes that did not print on the printer; printed, oldest first, when it connects.
    private(set) var unprinted: Set<String> = []
    /// Faxes on their way to the printer now.
    private(set) var sending: Set<String> = []
    @ObservationIgnored private var catchingUp = false

    private var pollTask: Task<Void, Never>?

    init(store: FaxStore = .shared, printer: PrinterService = PrinterService()) {
        self.store = store
        self.printer = printer
        self.config = store.loadConfig()
        self.faxes = store.listFaxes()
        self.unprinted = store.loadUnprinted()
        printer.onReady = { [weak self] in self?.printUnprinted() }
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

    /// Renames the machine set up already, keeping its claim.
    func rename(_ name: String) throws {
        guard var current = config else { return }
        current.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try store.saveConfig(current)
        config = current
    }

    /// Step 2 of setup: claims `number` for this phone with the code texted to
    /// it, or with none when the server said none is needed.
    func register(name: String, number rawNumber: String, server: String, code: String?) async throws {
        let (number, url) = try Self.validate(number: rawNumber, server: server)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let reg = try await APIClient(server: url).register(name: name, number: number, code: code)
            let next = MachineConfig(server: server, name: name, number: number, machineID: reg.id, token: reg.token, handle: reg.handle)
            try store.saveConfig(next)
            stopPolling()
            config = next
            Log.machine.info("Registered machine \(reg.id, privacy: .public)")
            startPolling()
        } catch {
            let failure = ClaimFailure.from(error)
            Log.machine.error("Register failed: \(String(describing: failure), privacy: .public)")
            throw failure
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
        unprinted = store.loadUnprinted()
    }

    // MARK: The printer

    /// True when the roll should show this fax as not printed.
    func isUnprinted(_ fax: SavedFax) -> Bool {
        unprinted.contains(fax.id) && !sending.contains(fax.id)
    }

    /// Prints a fax on the printer, if one is set up. The fax is unprinted
    /// until the paper has it, so one that does not print (or is cut off by
    /// the app being suspended) prints when the printer next connects.
    func sendToPrinter(_ fax: SavedFax) {
        guard printer.chosen != nil, !sending.contains(fax.id) else { return }
        mark(fax.id, unprinted: true)
        sending.insert(fax.id)
        Task { await printClaimed(fax) }
    }

    /// Prints a fax; nil when it is on its way to the printer already.
    private func printOnPaper(_ fax: SavedFax) async -> Bool? {
        guard printer.chosen != nil, !sending.contains(fax.id) else { return nil }
        sending.insert(fax.id)
        return await printClaimed(fax)
    }

    /// Prints a fax already in `sending`, with background time to finish.
    @discardableResult
    private func printClaimed(_ fax: SavedFax) async -> Bool {
        let work = BackgroundWork("Print \(fax.id)")
        work.begin()
        defer {
            sending.remove(fax.id)
            work.end()
        }
        do {
            guard let rows = PrintRows(contentsOf: store.imageURL(for: fax)) else { throw PrinterError.badImage }
            try await printer.print(rows)
            Log.machine.info("Printed \(fax.id, privacy: .public) on the printer")
            mark(fax.id, unprinted: false)
            return true
        } catch {
            Log.machine.error("\(fax.id, privacy: .public) did not print: \(error.localizedDescription, privacy: .public)")
            mark(fax.id, unprinted: true)
            return false
        }
    }

    /// Every unprinted fax, oldest first, stopping at the first that fails.
    /// Called when the printer connects, in the background too.
    func printUnprinted() {
        guard !catchingUp else { return }
        catchingUp = true
        let work = BackgroundWork("Print unprinted")
        work.begin()
        let list = Self.toPrint(faxes: faxes, unprinted: unprinted, sending: sending)
        if !list.isEmpty { Log.machine.info("Printing \(list.count) unprinted") }
        Task {
            defer {
                catchingUp = false
                work.end()
            }
            for fax in list {
                // Printed meanwhile, or another job has it.
                guard unprinted.contains(fax.id), let printed = await printOnPaper(fax) else { continue }
                if !printed { break }
            }
        }
    }

    /// The unprinted faxes to print when the printer connects, oldest first,
    /// leaving out those on their way to it already.
    nonisolated static func toPrint(faxes: [SavedFax], unprinted: Set<String>, sending: Set<String>) -> [SavedFax] {
        faxes.filter { unprinted.contains($0.id) && !sending.contains($0.id) }
    }

    /// In a background refresh, after the poll: waits, until `deadline`, for
    /// the printer to connect and take every unprinted fax. What does not
    /// print in time stays unprinted and prints on the next connect.
    func finishPrinting(by deadline: Date) async {
        guard printer.chosen != nil else { return }
        while Date() < deadline,
              Self.keepsWaiting(status: printer.status, busy: catchingUp || !sending.isEmpty,
                                unprinted: !unprinted.isEmpty) {
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.machine.info("Background printing done; \(self.unprinted.count) unprinted")
    }

    /// Whether a background refresh should keep waiting on the printer: while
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

    func mark(_ id: String, unprinted on: Bool) {
        if on { unprinted.insert(id) } else { unprinted.remove(id) }
        store.saveUnprinted(unprinted)
    }

    /// Forgets the printer and with it which faxes did not print.
    func forgetPrinter() {
        printer.forget()
        unprinted = []
        store.saveUnprinted([])
    }

    @ObservationIgnored private var imageCache: [String: UIImage] = [:]

    func image(for fax: SavedFax) -> UIImage? {
        if let cached = imageCache[fax.id] { return cached }
        let image = UIImage(contentsOfFile: store.imageURL(for: fax).path)
        imageCache[fax.id] = image
        return image
    }
}
