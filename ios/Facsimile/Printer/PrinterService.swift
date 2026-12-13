//  The printing side follows CTP500-Print-Server
//  (https://github.com/jamesccupps/CTP500-Print-Server): dialect detection from
//  ctp500/printer.py `_detect`, the ready check and the wait for the job's
//  closing state reply from esp32/printbox/catprinter.cpp, and its Low Energy
//  service, characteristics, flow control and write pacing. Its licence:
//
//  MIT License
//
//  Copyright (c) 2026 James Cupps
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.

@preconcurrency import CoreBluetooth
import Foundation
import OSLog

/// The language a printer speaks: the cat dialect's framed packets, or the
/// ESC/POS subset some CTP500s speak.
enum PrinterDialect: String, Codable, Sendable {
    case cat, escpos

    /// As shown on the Printer page.
    var label: String {
        switch self {
        case .cat: "CAT"
        case .escpos: "ESC/POS"
        }
    }
}

/// The printer this phone remembers. One per phone.
struct PrinterChoice: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var profile: CatProtocol.Profile
    /// Known once the printer has connected and been asked.
    var dialect: PrinterDialect?

    init(id: UUID, name: String, profile: CatProtocol.Profile? = nil, dialect: PrinterDialect? = nil) {
        self.id = id
        self.name = name
        self.profile = profile ?? CatProtocol.Profile(name: name)
        self.dialect = dialect
    }

    /// A printer remembered before profiles takes its profile from its name.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = try c.decode(String.self, forKey: .name)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: name,
                  profile: try c.decodeIfPresent(CatProtocol.Profile.self, forKey: .profile),
                  dialect: try c.decodeIfPresent(PrinterDialect.self, forKey: .dialect))
    }
}

enum PrinterError: LocalizedError, Equatable {
    case noBluetooth
    case notChosen
    case notConnected
    case noService
    case noAnswer
    case didNotConnect
    case notReady
    case unconfirmed
    case disconnected
    case stalled
    case badImage

    var errorDescription: String? {
        switch self {
        case .noBluetooth: "BLUETOOTH IS NOT ON."
        case .notChosen: "NO PRINTER IS SET UP."
        case .notConnected: "THE PRINTER IS NOT CONNECTED."
        case .noService: "THIS IS NOT A PRINTER FACSIMILE CAN USE."
        case .noAnswer: "THE PRINTER DID NOT ANSWER. AN IPHONE CAN ONLY REACH A PRINTER OVER BLUETOOTH LOW ENERGY."
        case .didNotConnect: "THE PRINTER DID NOT CONNECT. IS IT ON, AND NOT CONNECTED TO ANOTHER PHONE?"
        case .notReady: "THE PRINTER IS OUT OF PAPER OR ITS LID IS OPEN."
        case .unconfirmed: "THE PRINTER DID NOT SAY IT HAD PRINTED."
        case .disconnected: "THE PRINTER DISCONNECTED."
        case .stalled: "THE PRINTER STOPPED TAKING DATA."
        case .badImage: "THE FAX COULD NOT BE READ."
        }
    }
}

/// A receipt printer (the CTP500 and its kin) over Bluetooth Low Energy:
/// scan, connect, find which dialect it speaks, print, and keep a standing
/// connect to the remembered printer.
///
/// The standing connect is a `connect` with no timeout, asked for whenever a
/// printer is remembered and not connected: at launch, on a disconnect, on a
/// restore. iOS keeps it pending and completes it when the printer turns on
/// or comes in range, with the app suspended too (`bluetooth-central`), and
/// relaunches the app to hand it back if iOS ended it (state restoration).
/// The link is never closed for being idle.
///
/// iOS reaches only Low Energy. Cat printers serve AE01/AE02 (in AE30, or
/// AF30) and speak the cat dialect there. Some CTP500s ("Stone Printer")
/// serve only the ISSC transparent UART, which carries either dialect, so
/// the dialect is asked for there. An ESC/POS unit reachable only over
/// Bluetooth Classic RFCOMM is out of reach: iOS keeps RFCOMM for MFi.
@MainActor
@Observable
final class PrinterService: NSObject {
    enum Radio: Equatable {
        case unknown, unsupported, unauthorized, off, on
    }

    enum Status: Equatable {
        /// No printer set up, or Bluetooth is not on.
        case idle
        /// The remembered printer is out of range or off; connects when it comes.
        case waiting
        case connecting
        case ready
        case printing
        case failed(String)
    }

    struct Found: Identifiable, Equatable {
        var id: UUID
        var name: String
        /// Advertises a printer's service or has a printer's name.
        var likely = false
    }

    /// Advertised by cat printers: AE30 on most, AF30 on some (the P1
    /// advertises AF30 and serves AE30). Either is matched, and the one
    /// holding AE01 and AE02 is used.
    static let services = [CBUUID(string: "AE30"), CBUUID(string: "AF30")]
    static let writeID = CBUUID(string: "AE01")
    static let notifyID = CBUUID(string: "AE02")
    /// The ISSC (Microchip) transparent UART, which some CTP500s ("Stone
    /// Printer") serve over Low Energy instead of AE30. It carries either
    /// dialect.
    static let uartService = CBUUID(string: "49535343-FE7D-4AE5-8FA9-9FAFD205E455")
    static let uartWriteID = CBUUID(string: "49535343-8841-43F4-A8D4-ECBE34729BB3")
    static let uartNotifyID = CBUUID(string: "49535343-1E4D-4BD9-BA61-23C647249616")
    /// ESC/POS over Low Energy with no cat dialect to ask: Phomemo's `FF00`
    /// (write `FF02`, notify `FF01`), the generic `18F0` (write `2AF1`) and
    /// the Gprinter-style `E7810A71-…` (write `BEF8D6C9-…`). A link on one of
    /// these is ESC/POS without asking.
    static let escPosServices: [(service: CBUUID, write: CBUUID, notify: CBUUID?)] = [
        (CBUUID(string: "FF00"), CBUUID(string: "FF02"), CBUUID(string: "FF01")),
        (CBUUID(string: "18F0"), CBUUID(string: "2AF1"), CBUUID(string: "2AF0")),
        (CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"), CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"), nil),
    ]
    static let allServices = services + [uartService] + escPosServices.map(\.service)
    /// About what the reference found a printer takes over Low Energy before
    /// its buffer overflows (112 bytes each 20 ms); flow control does the rest.
    static let bytesPerSecond = 5600.0
    /// The P1 takes chunks of at most 180 bytes, 4 ms apart (iPrint's pacing).
    static let p1Chunk = 180
    static let p1Gap = Duration.milliseconds(4)
    /// The central's restore identifier: iOS hands back its peripherals when
    /// it relaunches the app for a Bluetooth event.
    static let restoreID = "com.artifact.facsimile.printer"

    private(set) var radio = Radio.unknown
    private(set) var status = Status.idle
    private(set) var chosen: PrinterChoice?
    private(set) var found: [Found] = []
    private(set) var scanning = false
    /// The printer picked from the list and being checked.
    private(set) var trying: UUID?
    /// The connected printer is reached through the ISSC UART.
    private(set) var isUart = false
    /// The connected printer is reached through an ESC/POS-only service.
    @ObservationIgnored private var isEscPosLink = false

    /// Called each time the printer connects and answers.
    @ObservationIgnored var onReady: (@MainActor () -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var seen: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var writer: CBCharacteristic?
    @ObservationIgnored private var writeAcks = 0
    @ObservationIgnored private var writeFailed = false
    @ObservationIgnored private var notifier: CBCharacteristic?
    @ObservationIgnored private var servicesLeft = 0
    @ObservationIgnored private var inbox: [UInt8] = []
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var dialect: PrinterDialect?
    @ObservationIgnored private var lastState: CatProtocol.State?
    @ObservationIgnored private var stateReplies = 0
    @ObservationIgnored private var pending: PrinterChoice?
    @ObservationIgnored private var wantScan = false
    @ObservationIgnored private var scanStop: Task<Void, Never>?
    @ObservationIgnored private var connectTimeout: Task<Void, Never>?
    @ObservationIgnored private var detectTask: Task<Void, Never>?
    @ObservationIgnored private var queue: Task<Void, Never>?
    /// Restored peripherals that are not the remembered printer, let go of
    /// once Bluetooth is on.
    @ObservationIgnored private var toRelease: [CBPeripheral] = []
    /// Keeps the app running from a connect until the printer answers, so a
    /// connect that wakes a suspended app gets as far as printing.
    @ObservationIgnored private let linkWork = BackgroundWork("Printer link")

    private static let key = "printer"
    private let log = Logger(subsystem: Log.subsystem, category: "printer")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key) {
            chosen = try? JSONDecoder().decode(PrinterChoice.self, from: data)
        }
        super.init()
    }

    /// Starts Bluetooth at launch when a printer is remembered (permission
    /// was given when it was set up).
    func start() {
        if chosen != nil { activate() }
    }

    /// Starts Bluetooth; the first time, iOS asks for permission.
    func activate() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: nil,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreID])
    }

    var isReady: Bool { status == .ready }

    // MARK: Choosing

    func scan() {
        activate()
        guard let central, radio == .on else {
            wantScan = true
            return
        }
        found = found.filter { $0.id == chosen?.id }
        // Not filtered by service: a Stone Printer may not advertise one.
        central.scanForPeripherals(withServices: nil)
        scanning = true
        scanStop?.cancel()
        scanStop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { self?.stopScan() }
        }
        log.info("Scanning")
    }

    func stopScan() {
        wantScan = false
        scanStop?.cancel()
        scanning = false
        // Keep scanning for the remembered printer if it was not found.
        if peripheral == nil, chosen != nil, radio == .on { return }
        central?.stopScan()
    }

    /// Connects to a printer from the list and checks it answers in the cat
    /// dialect; only then is it remembered.
    func choose(_ printer: Found) {
        guard let p = seen[printer.id] else { return }
        stopScan()
        central?.stopScan()
        drop()
        pending = PrinterChoice(id: printer.id, name: printer.name)
        trying = printer.id
        connect(p, timeout: 12)
    }

    func forget() {
        drop()
        chosen = nil
        pending = nil
        trying = nil
        defaults.removeObject(forKey: Self.key)
        status = .idle
        log.info("Forgot the printer")
    }

    // MARK: Printing

    /// Prints one job, after any before it. Throws when the printer is not
    /// connected rather than waiting for it.
    func print(_ rows: PrintRows) async throws {
        let previous = queue
        let job = Task { @MainActor in
            await previous?.value
            try await self.run(rows)
        }
        queue = Task { _ = try? await job.value }
        try await job.value
    }

    private func run(_ rows: PrintRows) async throws {
        guard radio == .on else { throw PrinterError.noBluetooth }
        guard chosen != nil else { throw PrinterError.notChosen }
        guard status == .ready, let p = peripheral, let w = writer, p.state == .connected else {
            throw PrinterError.notConnected
        }
        status = .printing
        defer { if status == .printing { status = .ready } }
        if dialect == .escpos { return try await runEscPos(rows, to: p, via: w) }
        // Out of paper or an open lid would swallow the job without a word.
        if let state = await askState(timeout: 1.5), state.blocking { throw PrinterError.notReady }
        let profile = chosen?.profile ?? .ctp500
        let job = await Task.detached(priority: .userInitiated) { rows.job(for: profile) }.value
        let before = stateReplies
        log.info("Sending \(job.count) bytes, \(rows.height) rows, \(profile.rawValue, privacy: .public)")
        try await send(job, to: p, via: w, profile: profile)
        // The job ends with a state request (after A8 on the P1), answered
        // when the printer gets there.
        let limit = 8 + Double(rows.height + 96) * 0.025
        guard await waitForState(after: before, timeout: limit) else { throw PrinterError.unconfirmed }
        if lastState?.blocking == true { throw PrinterError.notReady }
        log.info("Printed \(rows.height) rows")
    }

    /// ESC/POS says nothing back: the job counts as printed once every byte
    /// is written.
    private func runEscPos(_ rows: PrintRows, to p: CBPeripheral, via w: CBCharacteristic) async throws {
        let profile = chosen?.profile ?? .ctp500
        let job = await Task.detached(priority: .userInitiated) { rows.escPosJob(for: profile) }.value
        if w.properties.contains(.write) {
            log.info("Sending \(job.count) bytes, \(rows.height) rows, ESC/POS, \(profile.rawValue, privacy: .public), acknowledged")
            try await sendAcknowledged(job, to: p, via: w)
        } else {
            log.info("Sending \(job.count) bytes, \(rows.height) rows, ESC/POS, \(profile.rawValue, privacy: .public)")
            try await send(job, to: p, via: w, profile: .ctp500, flow: false)
        }
        log.info("Sent \(rows.height) rows")
    }

    /// ESC/POS has no flow control, and a write without response can be
    /// dropped by the printer's Bluetooth module when its buffer to the
    /// printer is full, which leaves the printer waiting for the rest of an
    /// image. A write with response is held until the module takes it, so the
    /// module sets the pace. A few writes are kept in flight, with no pacing
    /// of our own, so the data keeps up with the print head and the paper
    /// does not stop and start between chunks.
    private func sendAcknowledged(_ bytes: [UInt8], to p: CBPeripheral, via w: CBCharacteristic) async throws {
        let chunk = Self.ackedChunk(max: p.maximumWriteValueLength(for: .withResponse))
        let start = writeAcks
        writeFailed = false
        var i = 0
        var sent = 0
        var waited = 0.0
        while i < bytes.count || writeAcks - start < sent {
            guard p.state == .connected else { throw PrinterError.disconnected }
            if writeFailed {
                log.error("Write refused near byte \(i) of \(bytes.count)")
                throw PrinterError.stalled
            }
            if i < bytes.count, sent - (writeAcks - start) < Self.ackedInFlight {
                let n = min(chunk, bytes.count - i)
                p.writeValue(Data(bytes[i..<(i + n)]), for: w, type: .withResponse)
                i += n
                sent += 1
                waited = 0
                continue
            }
            guard waited < Self.ackTimeout else {
                log.error("No acknowledgement near byte \(i) of \(bytes.count)")
                throw PrinterError.stalled
            }
            let acks = writeAcks
            try await Task.sleep(for: .milliseconds(2))
            waited = writeAcks == acks ? waited + 0.002 : 0
        }
    }

    /// Chunk size for acknowledged writes: what iOS allows for one write, at
    /// most 512 bytes.
    nonisolated static func ackedChunk(max allowed: Int) -> Int { Swift.max(20, Swift.min(512, allowed)) }
    static let ackedInFlight = 3
    static let ackTimeout = 10.0

    private func send(_ bytes: [UInt8], to p: CBPeripheral, via w: CBCharacteristic,
                      profile: CatProtocol.Profile, flow: Bool = true) async throws {
        let mtu = max(20, p.maximumWriteValueLength(for: .withoutResponse))
        let chunk = profile == .p1 ? min(Self.p1Chunk, mtu) : mtu
        var i = 0
        while i < bytes.count {
            var waited = 0.0
            while (flow && paused) || !p.canSendWriteWithoutResponse {
                guard p.state == .connected else { throw PrinterError.disconnected }
                guard waited < 20 else { throw PrinterError.stalled }
                try await Task.sleep(for: .milliseconds(10))
                waited += 0.01
            }
            guard p.state == .connected else { throw PrinterError.disconnected }
            let n = min(chunk, bytes.count - i)
            p.writeValue(Data(bytes[i..<(i + n)]), for: w, type: .withoutResponse)
            i += n
            switch profile {
            case .p1: try await Task.sleep(for: Self.p1Gap)
            default: try await Task.sleep(for: .seconds(Double(n) / Self.bytesPerSecond))
            }
        }
    }

    /// Asks for the printer's state; nil when it does not answer in time.
    private func askState(timeout: Double) async -> CatProtocol.State? {
        guard let p = peripheral, let w = writer, p.state == .connected else { return nil }
        let before = stateReplies
        p.writeValue(Data(CatProtocol.stateRequest()), for: w, type: .withoutResponse)
        return await waitForState(after: before, timeout: timeout) ? lastState : nil
    }

    private func waitForState(after count: Int, timeout: Double) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while stateReplies == count {
            guard Date() < end, peripheral?.state == .connected else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    // MARK: Connection

    private func connect(_ p: CBPeripheral, timeout: Double?) {
        guard let central else { return }
        peripheral = p
        p.delegate = self
        status = timeout == nil ? .waiting : .connecting
        central.connect(p)
        connectTimeout?.cancel()
        if let timeout {
            connectTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled, let self, self.peripheral === p, self.status != .ready else { return }
                self.fail(.didNotConnect)
            }
        }
    }

    /// Picks up the printer where Bluetooth left it: a restored printer is
    /// linked if connected, left to its pending connect if connecting, and
    /// asked for again otherwise; with none, the standing connect is made.
    private func resume() {
        guard let p = peripheral, pending == nil else { return reconnect() }
        switch p.state {
        case .connected:
            if writer == nil { linked(p) }
        case .connecting:
            status = .waiting
        default:
            connect(p, timeout: nil)
        }
    }

    /// Connects to the remembered printer whenever it is in range.
    private func reconnect() {
        guard let central, radio == .on, let chosen, peripheral == nil, pending == nil else { return }
        if let p = central.retrievePeripherals(withIdentifiers: [chosen.id]).first {
            seen[p.identifier] = p
            connect(p, timeout: nil)
        } else {
            status = .waiting
            central.scanForPeripherals(withServices: nil)
        }
    }

    /// Lets go of the current printer without forgetting it.
    private func drop() {
        connectTimeout?.cancel()
        detectTask?.cancel()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        writer = nil
        notifier = nil
        isUart = false
        isEscPosLink = false
        dialect = nil
        inbox = []
        paused = false
        linkWork.end()
    }

    /// The printer connected (or was restored connected): find its link,
    /// then its dialect.
    private func linked(_ p: CBPeripheral) {
        linkWork.begin()
        status = .connecting
        writer = nil
        notifier = nil
        isUart = false
        isEscPosLink = false
        p.discoverServices(Self.allServices)
    }

    private func fail(_ error: PrinterError) {
        log.error("Printer: \(error.localizedDescription, privacy: .public)")
        let wasPending = pending != nil
        drop()
        pending = nil
        trying = nil
        status = .failed(error.localizedDescription)
        // A remembered printer is tried again when it next comes in range;
        // the wait runs in the background too.
        if !wasPending, chosen != nil {
            let work = BackgroundWork("Printer retry")
            work.begin()
            Task { [weak self] in
                defer { work.end() }
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.peripheral == nil else { return }
                self.reconnect()
            }
        }
    }

    /// Asks in the cat dialect twice, 1.5 s then 2.5 s, as a printer that
    /// just woke up can miss the first question (CTP500-Print-Server's
    /// `_detect`). On AE01/AE02 no answer means not a printer this phone can
    /// use; on the ISSC UART it means ESC/POS.
    private func detect() {
        detectTask?.cancel()
        let uart = isUart
        detectTask = Task { [weak self] in
            // The first notification can be missed right after subscribing.
            try? await Task.sleep(for: .milliseconds(300))
            for wait in [1.5, 2.5] {
                guard let self, !Task.isCancelled else { return }
                if await self.askState(timeout: wait) != nil {
                    self.becameReady(.cat)
                    return
                }
            }
            guard let self, !Task.isCancelled else { return }
            if uart, self.peripheral?.state == .connected {
                self.becameReady(.escpos)
            } else {
                self.fail(.noAnswer)
            }
        }
    }

    private func becameReady(_ dialect: PrinterDialect) {
        connectTimeout?.cancel()
        self.dialect = dialect
        if var pending {
            pending.dialect = dialect
            chosen = pending
            save(pending)
            self.pending = nil
        } else if var chosen, chosen.dialect != dialect {
            chosen.dialect = dialect
            self.chosen = chosen
            save(chosen)
        }
        trying = nil
        status = .ready
        log.info("Printer ready: \(self.chosen?.name ?? "-", privacy: .public), \(self.chosen?.profile.rawValue ?? "-", privacy: .public), \(dialect.label, privacy: .public)\(self.isUart ? " over ISSC" : "", privacy: .public)")
        if !scanning { central?.stopScan() }
        onReady?()
        // onReady takes its own background time for the printing.
        linkWork.end()
    }

    private func save(_ choice: PrinterChoice) {
        if let data = try? JSONEncoder().encode(choice) { defaults.set(data, forKey: Self.key) }
    }

    private func received(_ data: Data) {
        inbox += data
        let (packets, consumed) = CatProtocol.parse(inbox)
        inbox.removeFirst(consumed)
        if inbox.count > 4096 { inbox.removeAll() }
        if let pause = CatProtocol.flowSignal(packets) {
            paused = pause
            log.debug("Flow: \(pause ? "pause" : "resume", privacy: .public)")
        }
        if let state = CatProtocol.state(in: packets) {
            lastState = state
            stateReplies += 1
        }
    }
}

// Callbacks come on the main queue (the manager was made with queue nil).

extension PrinterService: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        radio = switch central.state {
        case .poweredOn: .on
        case .poweredOff: .off
        case .unauthorized: .unauthorized
        case .unsupported: .unsupported
        default: .unknown
        }
        log.info("Bluetooth: \(String(describing: self.radio), privacy: .public)")
        if radio == .on {
            for p in toRelease { central.cancelPeripheralConnection(p) }
            toRelease = []
            resume()
            if wantScan { scan() }
        } else {
            drop()
            scanning = false
            status = .idle
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        seen[id] = peripheral
        let named = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let uuids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        let likely = uuids.contains(where: Self.allServices.contains) || Self.looksLikePrinter(named)
        // The scan is unfiltered: nameless devices that look like nothing are left out.
        if (likely || !(named ?? "").isEmpty || id == chosen?.id), !found.contains(where: { $0.id == id }) {
            let name = named.flatMap { $0.isEmpty ? nil : $0 } ?? "PRINTER"
            found.append(Found(id: id, name: name, likely: likely))
            found.sort(by: Self.listOrder)
            log.info("Found \(name, privacy: .public)\(likely ? ", likely" : "", privacy: .public)")
        }
        if id == chosen?.id, self.peripheral == nil, pending == nil {
            connect(peripheral, timeout: nil)
        }
    }

    /// iOS relaunched the app for a Bluetooth event: take back the
    /// remembered printer's peripheral, connected or with its connect still
    /// pending. `centralManagerDidUpdateState` follows and resumes it.
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        let plan = Self.restore(chosen: chosen?.id, restored: restored.map { ($0.identifier, $0.state) })
        log.info("Restored \(restored.count) peripherals; adopting \(plan.adopt?.uuidString ?? "none", privacy: .public)")
        toRelease = restored.filter { plan.release.contains($0.identifier) }
        guard let id = plan.adopt, let p = restored.first(where: { $0.identifier == id }) else { return }
        seen[id] = p
        peripheral = p
        p.delegate = self
        status = p.state == .connected ? .connecting : .waiting
        if p.state == .connected { linkWork.begin() }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        log.info("Printer connected")
        linked(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        fail(.didNotConnect)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        log.info("Printer disconnected")
        if pending != nil {
            fail(.didNotConnect)
            return
        }
        drop()
        // Wait for it to come back; iOS keeps the connect pending.
        if chosen != nil, radio == .on {
            connect(peripheral, timeout: nil)
        } else {
            status = .idle
        }
    }
}

extension PrinterService {
    /// AE01 and AE02 from the first cat service holding both, else from
    /// wherever each is; else the ISSC UART's write and notify. `uart` is
    /// true for the UART.
    static func pick<C: CBAttribute>(in services: [(id: CBUUID, characteristics: [C])])
        -> (write: C, notify: C, uart: Bool)? {
        func first(_ id: CBUUID, in s: [C]) -> C? { s.first { $0.uuid == id } }
        let cat = services.filter { Self.services.contains($0.id) }.map(\.characteristics)
        for s in cat {
            if let w = first(writeID, in: s), let n = first(notifyID, in: s) { return (w, n, false) }
        }
        if let w = cat.lazy.compactMap({ first(writeID, in: $0) }).first,
           let n = cat.lazy.compactMap({ first(notifyID, in: $0) }).first {
            return (w, n, false)
        }
        for s in services where s.id == uartService {
            if let w = first(uartWriteID, in: s.characteristics), let n = first(uartNotifyID, in: s.characteristics) {
                return (w, n, true)
            }
        }
        return nil
    }

    /// The write (and notify, where there is one) of the first ESC/POS-only
    /// service holding its write, in `escPosServices` order.
    static func pickEscPos<C: CBAttribute>(in services: [(id: CBUUID, characteristics: [C])]) -> (write: C, notify: C?)? {
        for known in escPosServices {
            for s in services where s.id == known.service {
                guard let w = s.characteristics.first(where: { $0.uuid == known.write }) else { continue }
                return (w, known.notify.flatMap { id in s.characteristics.first { $0.uuid == id } })
            }
        }
        return nil
    }

    /// A name a receipt printer goes by, as the Android app's
    /// `looksLikePrinter`.
    static func looksLikePrinter(_ name: String?) -> Bool {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        let n = name.lowercased()
        return ["printer", "ctp", "coreprint", "core print", "yhk"].contains { n.contains($0) }
            || CatProtocol.Profile(name: name) != .ctp500
    }

    /// What to do with the peripherals iOS hands back on a restore.
    struct Restore: Equatable {
        /// The remembered printer, connected or connecting, to take back.
        var adopt: UUID?
        /// Peripherals that are not the remembered printer, to let go of.
        var release: [UUID] = []
    }

    /// The remembered printer is taken back when connected or connecting
    /// (its pending connect carries on); disconnected, it gets a fresh
    /// standing connect instead. Anything else, or everything when no
    /// printer is remembered, is let go of.
    static func restore(chosen: UUID?, restored: [(id: UUID, state: CBPeripheralState)]) -> Restore {
        var plan = Restore()
        for (id, state) in restored {
            if id == chosen {
                if state == .connected || state == .connecting { plan.adopt = id }
            } else if state != .disconnected {
                plan.release.append(id)
            }
        }
        return plan
    }

    /// Likely printers first, then by name.
    static func listOrder(_ a: Found, _ b: Found) -> Bool {
        if a.likely != b.likely { return a.likely }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}

extension PrinterService: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else { return }
        let services = (peripheral.services ?? []).filter { Self.allServices.contains($0.uuid) }
        log.info("Services: \(services.map(\.uuid.uuidString).joined(separator: ", "), privacy: .public)")
        guard error == nil, !services.isEmpty else { return fail(.noService) }
        servicesLeft = services.count
        for service in services {
            let ids: [CBUUID] = if service.uuid == Self.uartService {
                [Self.uartWriteID, Self.uartNotifyID]
            } else if let known = Self.escPosServices.first(where: { $0.service == service.uuid }) {
                [known.write] + (known.notify.map { [$0] } ?? [])
            } else {
                [Self.writeID, Self.notifyID]
            }
            peripheral.discoverCharacteristics(ids, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral else { return }
        servicesLeft -= 1
        guard servicesLeft == 0 else { return }
        let services = (peripheral.services ?? []).filter { Self.allServices.contains($0.uuid) }
        let found = services.map { ($0.uuid, $0.characteristics ?? []) }
        let profile = (pending ?? chosen)?.profile ?? .ctp500
        // A printer that speaks only ESC/POS is not asked in the cat dialect:
        // its own service first, else the ISSC UART.
        if profile.escPosOnly || Self.pick(in: found) == nil, let link = Self.pickEscPos(in: found) {
            writer = link.write
            notifier = link.notify
            isEscPosLink = true
            log.info("Writing ESC/POS to \(link.write.uuid.uuidString, privacy: .public), MTU \(peripheral.maximumWriteValueLength(for: .withoutResponse))")
            if let n = link.notify, !n.isNotifying { peripheral.setNotifyValue(true, for: n) }
            return becameReady(.escpos)
        }
        guard let link = Self.pick(in: found) else {
            return fail(.noService)
        }
        writer = link.write
        notifier = link.notify
        isUart = link.uart
        log.info("Writing to \(link.write.uuid.uuidString, privacy: .public), MTU \(peripheral.maximumWriteValueLength(for: .withoutResponse))")
        if profile.escPosOnly {
            // Over the ISSC UART: ESC/POS without asking.
            isEscPosLink = true
            if !link.notify.isNotifying { peripheral.setNotifyValue(true, for: link.notify) }
            return becameReady(.escpos)
        }
        peripheral.setNotifyValue(true, for: link.notify)
        // A restored link may be subscribed already and not call back.
        if link.notify.isNotifying { detect() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic.uuid == notifier?.uuid, !isEscPosLink else { return }
        guard error == nil, characteristic.isNotifying else { return fail(.noService) }
        detect()
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral else { return }
        if let error {
            log.error("Write failed: \(error.localizedDescription, privacy: .public)")
            writeFailed = true
        }
        writeAcks += 1
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, error == nil, let value = characteristic.value else { return }
        // ESC/POS-only printers' replies (Phomemo's 1A …) are not cat packets.
        if isEscPosLink { return }
        received(value)
    }
}
