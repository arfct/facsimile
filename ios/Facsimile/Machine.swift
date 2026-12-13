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
        self.sent = store.listSent()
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
        unprinted = store.loadUnprinted()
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

    /// True when the roll should show this fax as not printed.
    func isUnprinted(_ fax: SavedFax) -> Bool {
        unprinted.contains(fax.id) && !sending.contains(fax.id)
    }

    /// Prints a fax on the printer, if one is set up. A fax that does not
    /// print is marked on the roll and printed when the printer connects.
    func sendToPrinter(_ fax: SavedFax) {
        guard printer.chosen != nil else { return }
        Task { await printOnPaper(fax) }
    }

    @discardableResult
    private func printOnPaper(_ fax: SavedFax) async -> Bool {
        guard printer.chosen != nil, !sending.contains(fax.id) else { return false }
        sending.insert(fax.id)
        defer { sending.remove(fax.id) }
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
    func printUnprinted() {
        guard !catchingUp else { return }
        catchingUp = true
        Task {
            defer { catchingUp = false }
            for fax in faxes where unprinted.contains(fax.id) {
                guard await printOnPaper(fax) else { break }
            }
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

    /// Sets up the e-reader at `host`: a reader token from the server, the
    /// plugin on the reader, then the newest fax as its first page.
    func installReader(host: String) async throws {
        guard let config, let id = config.machineID, let client = APIClient(config: config) else {
            throw ReaderInstaller.Failure(message: "CLAIM A NUMBER FIRST")
        }
        let token = try await client.addReader(machineID: id)
        try await ReaderInstaller(host: host).install(server: config.server, token: token)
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
