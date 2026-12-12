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

/// The printer this phone remembers. One per phone.
struct PrinterChoice: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var profile: CatProtocol.Profile

    init(id: UUID, name: String, profile: CatProtocol.Profile? = nil) {
        self.id = id
        self.name = name
        self.profile = profile ?? CatProtocol.Profile(name: name)
    }

    /// A printer remembered before profiles takes its profile from its name.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = try c.decode(String.self, forKey: .name)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: name,
                  profile: try c.decodeIfPresent(CatProtocol.Profile.self, forKey: .profile))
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
        case .noAnswer: "THE PRINTER DID NOT ANSWER. AN IPHONE CAN ONLY PRINT ON CAT PRINTERS OVER BLUETOOTH LOW ENERGY."
        case .didNotConnect: "THE PRINTER DID NOT CONNECT. IS IT ON, AND NOT CONNECTED TO ANOTHER PHONE?"
        case .notReady: "THE PRINTER IS OUT OF PAPER OR ITS LID IS OPEN."
        case .unconfirmed: "THE PRINTER DID NOT SAY IT HAD PRINTED."
        case .disconnected: "THE PRINTER DISCONNECTED."
        case .stalled: "THE PRINTER STOPPED TAKING DATA."
        case .badImage: "THE FAX COULD NOT BE READ."
        }
    }
}

/// A cat-dialect receipt printer (the CTP500 and its kin) over Bluetooth Low
/// Energy: scan, connect, check that it speaks the dialect, print, and keep
/// reconnecting to the remembered printer while the app is open.
///
/// iOS reaches only Low Energy, so only the cat dialect: an ESC/POS unit needs
/// Bluetooth Classic RFCOMM, which iOS keeps for MFi accessories.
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
    }

    /// Advertised by cat printers: AE30 on most, AF30 on some (the P1
    /// advertises AF30 and serves AE30). Either is matched, and the one
    /// holding AE01 and AE02 is used.
    static let services = [CBUUID(string: "AE30"), CBUUID(string: "AF30")]
    static let writeID = CBUUID(string: "AE01")
    static let notifyID = CBUUID(string: "AE02")
    /// About what the reference found a printer takes over Low Energy before
    /// its buffer overflows (112 bytes each 20 ms); flow control does the rest.
    static let bytesPerSecond = 5600.0
    /// The P1 takes chunks of at most 180 bytes, 4 ms apart (iPrint's pacing).
    static let p1Chunk = 180
    static let p1Gap = Duration.milliseconds(4)

    private(set) var radio = Radio.unknown
    private(set) var status = Status.idle
    private(set) var chosen: PrinterChoice?
    private(set) var found: [Found] = []
    private(set) var scanning = false
    /// The printer picked from the list and being checked.
    private(set) var trying: UUID?

    /// Called each time the printer connects and answers.
    @ObservationIgnored var onReady: (@MainActor () -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var seen: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var writer: CBCharacteristic?
    @ObservationIgnored private var notifier: CBCharacteristic?
    @ObservationIgnored private var servicesLeft = 0
    @ObservationIgnored private var inbox: [UInt8] = []
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var lastState: CatProtocol.State?
    @ObservationIgnored private var stateReplies = 0
    @ObservationIgnored private var pending: PrinterChoice?
    @ObservationIgnored private var wantScan = false
    @ObservationIgnored private var scanStop: Task<Void, Never>?
    @ObservationIgnored private var connectTimeout: Task<Void, Never>?
    @ObservationIgnored private var detectTask: Task<Void, Never>?
    @ObservationIgnored private var queue: Task<Void, Never>?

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
        central = CBCentralManager(delegate: self, queue: nil)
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
        central.scanForPeripherals(withServices: Self.services)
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

    private func send(_ bytes: [UInt8], to p: CBPeripheral, via w: CBCharacteristic,
                      profile: CatProtocol.Profile) async throws {
        let mtu = max(20, p.maximumWriteValueLength(for: .withoutResponse))
        let chunk = profile == .p1 ? min(Self.p1Chunk, mtu) : mtu
        var i = 0
        while i < bytes.count {
            var waited = 0.0
            while paused || !p.canSendWriteWithoutResponse {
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
            case .ctp500: try await Task.sleep(for: .seconds(Double(n) / Self.bytesPerSecond))
            case .p1: try await Task.sleep(for: Self.p1Gap)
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

    /// Connects to the remembered printer whenever it is in range.
    private func reconnect() {
        guard let central, radio == .on, let chosen, peripheral == nil, pending == nil else { return }
        if let p = central.retrievePeripherals(withIdentifiers: [chosen.id]).first {
            seen[p.identifier] = p
            connect(p, timeout: nil)
        } else {
            status = .waiting
            central.scanForPeripherals(withServices: Self.services)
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
        inbox = []
        paused = false
    }

    private func fail(_ error: PrinterError) {
        log.error("Printer: \(error.localizedDescription, privacy: .public)")
        let wasPending = pending != nil
        drop()
        pending = nil
        trying = nil
        status = .failed(error.localizedDescription)
        // A remembered printer is tried again when it next comes in range.
        if !wasPending, chosen != nil {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.peripheral == nil else { return }
                self.reconnect()
            }
        }
    }

    /// Asks in the cat dialect twice, 1.5 s then 2.5 s, as a printer that
    /// just woke up can miss the first question. No answer: not a printer
    /// this phone can use.
    private func detect() {
        detectTask?.cancel()
        detectTask = Task { [weak self] in
            // The first notification can be missed right after subscribing.
            try? await Task.sleep(for: .milliseconds(300))
            for wait in [1.5, 2.5] {
                guard let self, !Task.isCancelled else { return }
                if await self.askState(timeout: wait) != nil {
                    self.becameReady()
                    return
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.fail(.noAnswer)
        }
    }

    private func becameReady() {
        connectTimeout?.cancel()
        if let pending {
            chosen = pending
            if let data = try? JSONEncoder().encode(pending) { defaults.set(data, forKey: Self.key) }
            self.pending = nil
        }
        trying = nil
        status = .ready
        log.info("Printer ready: \(self.chosen?.name ?? "-", privacy: .public), \(self.chosen?.profile.rawValue ?? "-", privacy: .public)")
        if !scanning { central?.stopScan() }
        onReady?()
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
            reconnect()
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
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "PRINTER"
        if !found.contains(where: { $0.id == id }) {
            found.append(Found(id: id, name: name))
            log.info("Found \(name, privacy: .public)")
        }
        if id == chosen?.id, self.peripheral == nil, pending == nil {
            connect(peripheral, timeout: nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        status = .connecting
        writer = nil
        notifier = nil
        peripheral.discoverServices(Self.services)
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
    /// AE01 and AE02 from the first service holding both, else from
    /// wherever each is.
    static func pair<C: Collection>(in services: [C]) -> (write: C.Element?, notify: C.Element?)
    where C.Element: CBAttribute {
        func first(_ id: CBUUID, in s: C) -> C.Element? { s.first { $0.uuid == id } }
        for s in services {
            if let w = first(writeID, in: s), let n = first(notifyID, in: s) { return (w, n) }
        }
        return (services.lazy.compactMap { first(writeID, in: $0) }.first,
                services.lazy.compactMap { first(notifyID, in: $0) }.first)
    }
}

extension PrinterService: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else { return }
        let services = (peripheral.services ?? []).filter { Self.services.contains($0.uuid) }
        guard error == nil, !services.isEmpty else { return fail(.noService) }
        servicesLeft = services.count
        for service in services {
            peripheral.discoverCharacteristics([Self.writeID, Self.notifyID], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral else { return }
        servicesLeft -= 1
        guard servicesLeft == 0 else { return }
        let services = (peripheral.services ?? []).filter { Self.services.contains($0.uuid) }
        (writer, notifier) = Self.pair(in: services.map { $0.characteristics ?? [] })
        guard writer != nil, let notifier else { return fail(.noService) }
        peripheral.setNotifyValue(true, for: notifier)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic.uuid == Self.notifyID else { return }
        guard error == nil, characteristic.isNotifying else { return fail(.noService) }
        detect()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, error == nil, let value = characteristic.value else { return }
        received(value)
    }
}
