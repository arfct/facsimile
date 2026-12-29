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


/// A printer added on this phone.
struct PrinterChoice: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var profile: CatProtocol.Profile
    /// Known once the printer has connected and been asked.
    var dialect: PrinterDialect?
    /// Prints received faxes. Off: kept, but nothing is queued for it.
    var enabled: Bool
    /// Sends the image stored before printing (GS ( L bands, GS 8 L blocks
    /// on the TM-m30III) where the model takes it; off falls back to GS v 0.
    var storeBands: Bool
    /// STORE THEN PRINT was set by hand (`setStoreBands`): kept when the
    /// model changes. Not set, `storeBands` follows the model's default.
    var storeBandsSet: Bool
    /// Prints the fax rotated 180°, so its bottom comes out first. On for
    /// the M02 family and the NT-861.
    var rotate: Bool
    /// A receipt printer cuts the paper after each fax. On by default.
    var cut: Bool
    /// A receipt printer beeps after each fax. Off by default.
    var beep: Bool
    /// Bluetooth (`ble`) or the network. Missing (a printer saved before
    /// network printers): Bluetooth.
    var transport: PrinterTransport
    /// A network printer's `host:port`; nil for Bluetooth.
    var address: String?

    var isNetwork: Bool { transport == .network }

    /// The dots a row its jobs take: the model's width, 384 for one that
    /// speaks the cat dialect. A fax is drawn this wide to print on it
    /// (`PrintWidth`).
    var printDots: Int { dialect == .cat ? PrintRows.dots : profile.dots }

    init(id: UUID, name: String, profile: CatProtocol.Profile? = nil, dialect: PrinterDialect? = nil,
         enabled: Bool = true, storeBands: Bool? = nil, rotate: Bool? = nil,
         cut: Bool = true, beep: Bool = false,
         transport: PrinterTransport = .ble, address: String? = nil, storeBandsSet: Bool = false) {
        self.id = id
        self.transport = transport
        self.address = address
        self.name = name
        self.profile = profile ?? CatProtocol.Profile(name: name)
        self.dialect = dialect
        self.enabled = enabled
        self.storeBands = storeBands ?? self.profile.storesBandsByDefault
        self.storeBandsSet = storeBandsSet
        self.rotate = rotate ?? self.profile.rotatesByDefault
        self.cut = cut
        self.beep = beep
    }

    /// The name shown. A network printer: its model's maker and model
    /// (`Profile.makerModel`), which its `GS I` answer gave; its saved name
    /// (`TM-M30III`) is not a Bluetooth name, and read as one it would show
    /// as the NETUM. A Bluetooth printer: maker and model when the advertised
    /// name gives them (`TM-m30III` shows as NETUM NT-861, `TM-m30III_xxxxxx`
    /// as EPSON TM-M30III), unless it was saved as another known model; else
    /// the advertised name. Same as Android's `SavedPrinter.displayName`.
    var displayName: String {
        if isNetwork { return profile.makerModel ?? name }
        if CatProtocol.Profile(name: name) != profile, let m = profile.makerModel { return m }
        return CatProtocol.Profile.modelName(advertised: name) ?? name
    }

    /// A printer remembered before profiles takes its profile from its name;
    /// one from before the list is on. One saved before CUT (no `cut` key)
    /// takes its model's ROTATE: the NT-861's default changed to on with it.
    /// STORE THEN PRINT: saved with `storeBandsSet`, both as saved. Saved
    /// before it, a TM-m30III takes the default, on since 2026-12-20 (an off
    /// there cannot be told from the old default, and on is what was asked
    /// for); any other model keeps its value, set by hand when it differs
    /// from the default. Same as Android's `PrinterBook.decode`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = try c.decode(String.self, forKey: .name)
        let cut = try c.decodeIfPresent(Bool.self, forKey: .cut)
        let rotate = try c.decodeIfPresent(Bool.self, forKey: .rotate)
        let profile = try c.decodeIfPresent(CatProtocol.Profile.self, forKey: .profile) ?? CatProtocol.Profile(name: name)
        let saved = try c.decodeIfPresent(Bool.self, forKey: .storeBands)
        let storeBands: Bool?
        let storeBandsSet: Bool
        if let set = try c.decodeIfPresent(Bool.self, forKey: .storeBandsSet) {
            storeBandsSet = set
            storeBands = saved
        } else if profile == .tmm30iii || saved == nil {
            storeBandsSet = false
            storeBands = nil
        } else {
            storeBandsSet = saved != profile.storesBandsByDefault
            storeBands = saved
        }
        self.init(id: try c.decode(UUID.self, forKey: .id), name: name,
                  profile: profile,
                  dialect: try c.decodeIfPresent(PrinterDialect.self, forKey: .dialect),
                  enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true,
                  storeBands: storeBands,
                  rotate: cut == nil ? nil : rotate,
                  cut: cut ?? true,
                  beep: try c.decodeIfPresent(Bool.self, forKey: .beep) ?? false,
                  transport: try c.decodeIfPresent(PrinterTransport.self, forKey: .transport) ?? .ble,
                  address: try c.decodeIfPresent(String.self, forKey: .address),
                  storeBandsSet: storeBandsSet)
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
    case noPrinterAtAddress
    case localNetworkDenied
    case notAnAddress
    case notReceiptPrinter
    /// It said over IPP it is a standard printer: its make and model.
    case standardPrinter(String)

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
        case .noPrinterAtAddress: "NO PRINTER AT THAT ADDRESS. IS IT ON, AND ON THIS PHONE'S NETWORK?"
        case .localNetworkDenied: "FACSIMILE MAY NOT USE THE LOCAL NETWORK. ALLOW IT IN SETTINGS."
        case .notAnAddress: "NOT AN ADDRESS."
        case .notReceiptPrinter: "THIS PRINTER DID NOT ANSWER AS A RECEIPT PRINTER. FACSIMILE PRINTS ON RECEIPT PRINTERS ONLY."
        case .standardPrinter(let m): "THIS IS A STANDARD PRINTER (\(m.uppercased())). FACSIMILE PRINTS ON RECEIPT PRINTERS ONLY."
        }
    }
}

/// The receipt printers added on this phone (the CTP500 and its kin) over
/// Bluetooth Low Energy: scan, add, connect, find which dialect each speaks,
/// print, and keep a standing connect to each printer that is on.
///
/// One central; one `PrinterLink` per printer, with its own peripheral,
/// state and job queue, so one printer failing or out of range leaves the
/// others printing (docs/plans/2026-12-13-fast-multi-printer.md).
///
/// The standing connect is a `connect` with no timeout, asked for whenever a
/// printer that is on is not connected: at launch, on a disconnect, on a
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
        /// Not connected, or Bluetooth is not on.
        case idle
        /// Out of range or off; connects when it comes.
        case waiting
        case connecting
        case ready
        case printing
        case failed(String)
    }

    struct Found: Identifiable, Equatable {
        var id: UUID
        var name: String
        /// How likely a printer it is, and the model it is added as.
        var match = PrinterMatch.other
        /// Advertises a printer's service or has a printer's name.
        var likely: Bool { match.likely }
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
    /// Every printer added, in the order added.
    private(set) var printers: [PrinterChoice] = []
    /// Each printer's status.
    private(set) var statuses: [UUID: Status] = [:]
    private(set) var found: [Found] = []
    private(set) var scanning = false
    /// The printer picked from the list and being checked.
    private(set) var trying: UUID?
    /// The one printer of before the list, when it was moved into the list
    /// at launch: its unprinted faxes are queued for it.
    @ObservationIgnored private(set) var migrated: PrinterChoice?
    /// The default machine: nil for ON SCREEN, or a printer. It gets every
    /// fax; a printer that is the default is always on.
    /// docs/plans/2026-12-13-fast-multi-printer.md, "Machines".
    private(set) var defaultMachine: UUID?

    /// Network printers found by the subnet search.
    private(set) var netFound: [NetPrinter.Probe] = []
    private(set) var netSearching = false
    /// iOS refused the local network: the search and network printers wait
    /// for Settings.
    private(set) var localNetworkDenied = false
    @ObservationIgnored private var netSearch: Task<Void, Never>?
    /// Printers whose last ESC/POS job was cut short: their next job starts
    /// with `RasterJobs.finishCutShort`.
    @ObservationIgnored var cutShort: Set<UUID> = []
    /// Each network printer's jobs, one after another.
    @ObservationIgnored private var netQueues: [UUID: Task<Void, Never>] = [:]
    /// Called with the list and the default whenever either is saved: the
    /// app copies them to the app group for the share extension's MYSELF
    /// list and the FAX sheet's preview width.
    @ObservationIgnored var onListChange: (([PrinterChoice], UUID?) -> Void)?

    /// How much of each printer's last job reached it: nothing until the
    /// first byte of the job goes, all once the last has.
    /// docs/plans/2026-12-19-print-once-nearest.md.
    @ObservationIgnored private(set) var sent: [UUID: PrintSent] = [:]
    /// Each connected Bluetooth printer's signal strength in dBm, read when
    /// it connects and after each job.
    @ObservationIgnored private(set) var rssi: [UUID: Int] = [:]

    func setSent(_ id: UUID, _ s: PrintSent) { sent[id] = s }
    func setRSSI(_ id: UUID, _ value: Int?) { rssi[id] = value }

    /// Called each time a printer connects and answers, with its ID.
    @ObservationIgnored var onReady: (@MainActor (UUID) -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private(set) var central: CBCentralManager?
    @ObservationIgnored private var seen: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var links: [UUID: PrinterLink] = [:]
    /// The link being checked before it is added.
    @ObservationIgnored private var candidate: PrinterLink?
    @ObservationIgnored private var wantScan = false
    @ObservationIgnored private var scanStop: Task<Void, Never>?
    /// Restored peripherals that are not a printer that is on, let go of
    /// once Bluetooth is on.
    @ObservationIgnored private var toRelease: [CBPeripheral] = []

    let log = Logger(subsystem: Log.subsystem, category: "printer")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: PrinterBook.key) {
            printers = PrinterBook.decode(data)
        } else if let data = defaults.data(forKey: PrinterBook.legacyKey),
                  let old = try? JSONDecoder().decode(PrinterChoice.self, from: data) {
            printers = PrinterBook.migrate(old, unprinted: []).list
            migrated = old
            defaults.removeObject(forKey: PrinterBook.legacyKey)
        }
        super.init()
        if migrated != nil {
            save()
            log.info("Moved \(self.migrated?.name ?? "-", privacy: .public) into the printer list")
        }
        loadDefault()
    }

    /// The default as stored; the first time, the first printer that is on,
    /// or ON SCREEN.
    private func loadDefault() {
        let stored = defaults.string(forKey: PrinterBook.defaultKey)
        let d = PrinterBook.defaultOf(stored, printers)
        defaultMachine = d
        if stored != PrinterBook.encodeDefault(d) {
            defaults.set(PrinterBook.encodeDefault(d), forKey: PrinterBook.defaultKey)
            if stored == nil { log.info("Default machine: \(d.flatMap { self.printer($0)?.name } ?? "ON SCREEN", privacy: .public)") }
        }
        // A printer that is the default is on.
        if let d, printer(d)?.enabled == false { update(d) { $0.enabled = true } }
    }

    func isDefault(_ id: UUID) -> Bool { defaultMachine == id }

    /// The printers a received fax goes to: the default, and every other
    /// printer that is on.
    var receivers: [PrinterChoice] { PrinterBook.receivers(printers, defaultMachine) }

    /// Makes a printer the default machine, or ON SCREEN with nil. A printer
    /// made the default turns on.
    func setDefault(_ id: UUID?) {
        if let id {
            guard let p = printer(id) else { return }
            if !p.enabled { setEnabled(id, true) }
        }
        defaultMachine = id
        defaults.set(PrinterBook.encodeDefault(id), forKey: PrinterBook.defaultKey)
        onListChange?(printers, defaultMachine)
        log.info("Default machine: \(id.flatMap { self.printer($0)?.name } ?? "ON SCREEN", privacy: .public)")
    }

    /// Starts Bluetooth at launch when a printer is added (permission was
    /// given when it was).
    func start() {
        if printers.contains(where: { !$0.isNetwork }) { activate() }
        checkNetworkPrinters()
    }

    /// Starts Bluetooth; the first time, iOS asks for permission.
    func activate() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: nil,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreID])
    }

    func printer(_ id: UUID) -> PrinterChoice? { printers.first { $0.id == id } }
    func status(of id: UUID) -> Status { statuses[id] ?? .idle }
    func isReady(_ id: UUID) -> Bool { status(of: id) == .ready }
    /// Some printer is added and on.
    var hasEnabled: Bool { printers.contains(where: \.enabled) }
    var enabled: [PrinterChoice] { printers.filter(\.enabled) }
    /// Bluetooth printers that are on: the ones a link is kept to.
    private var bluetoothEnabled: [PrinterChoice] { printers.filter { $0.enabled && !$0.isNetwork } }

    // MARK: The list

    private func save() {
        if let data = PrinterBook.encode(printers) { defaults.set(data, forKey: PrinterBook.key) }
        onListChange?(printers, defaultMachine)
    }

    func update(_ id: UUID, _ change: (inout PrinterChoice) -> Void) {
        guard let i = printers.firstIndex(where: { $0.id == id }) else { return }
        change(&printers[i])
        save()
    }

    func setStatus(_ id: UUID, _ status: Status) {
        statuses[id] = status
    }

    /// Turns a printer on or off. Off lets go of it; on reconnects.
    func setEnabled(_ id: UUID, _ on: Bool) {
        // The default prints every fax: make another machine the default first.
        if !on, isDefault(id) { return }
        update(id) { $0.enabled = on }
        if on {
            reconnect(id)
        } else {
            links[id]?.drop()
            links[id] = nil
            statuses[id] = .idle
            stopScanIfDone()
        }
    }

    func setStoreBands(_ id: UUID, _ on: Bool) { update(id) { $0.storeBands = on; $0.storeBandsSet = true } }

    func setRotate(_ id: UUID, _ on: Bool) { update(id) { $0.rotate = on } }

    func setCut(_ id: UUID, _ on: Bool) { update(id) { $0.cut = on } }

    func setBeep(_ id: UUID, _ on: Bool) { update(id) { $0.beep = on } }

    /// Removes a printer: its link goes; the caller drops its queue.
    func remove(_ id: UUID) {
        if isDefault(id) { setDefault(nil) }
        netQueues[id] = nil
        links[id]?.drop()
        links[id] = nil
        printers = PrinterBook.remove(printers, id)
        statuses[id] = nil
        save()
        stopScanIfDone()
        log.info("Removed a printer; \(self.printers.count) left")
    }

    /// Debug builds: printers made up for screens, none of them reachable.
    func debugReplace(_ list: [PrinterChoice], default id: UUID? = nil) {
        for l in links.values { l.drop() }
        links = [:]
        printers = list
        statuses = [:]
        save()
        setDefault(id)
    }

    /// Fills ADD MACHINE's NEARBY list without Bluetooth: each name, `+` first
    /// when it advertises a printer service.
    func debugFound(_ names: [String]) {
        found = names.map { n in
            let service = n.hasPrefix("+")
            let name = service ? String(n.dropFirst()) : n
            return Found(id: UUID(), name: name, match: PrinterMatch(name: name, advertisesService: service))
        }.sorted(by: Self.listOrder)
    }

    /// Fills the network search's results without a network: each address
    /// answers the status probe as an ESC/POS printer.
    func debugNetFound(_ addresses: [String]) {
        netFound = addresses.compactMap { NetPrinter.parseAddress($0) }
            .map { NetPrinter.Probe(host: $0.host, port: $0.port, status: .online, maker: "EPSON", model: "TM-m30III") }
    }

    // MARK: Adding

    func scan() {
        activate()
        guard let central, radio == .on else {
            wantScan = true
            return
        }
        found = []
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
        stopScanIfDone()
    }

    /// Keeps scanning while a printer that is on was not found to connect to.
    private func stopScanIfDone() {
        guard !scanning else { return }
        if radio == .on, bluetoothEnabled.contains(where: { links[$0.id] == nil }) { return }
        central?.stopScan()
    }

    /// Connects to a printer from the list and checks it answers; only then
    /// is it added.
    func choose(_ found: Found) {
        guard let p = seen[found.id], let central else { return }
        if printer(found.id) != nil { return }
        stopScan()
        candidate?.drop()
        let link = PrinterLink(service: self, choice: PrinterChoice(id: found.id, name: found.name), peripheral: p, central: central, pending: true)
        candidate = link
        trying = found.id
        link.connect(timeout: 12)
    }

    /// The candidate answered: added, on.
    func added(_ link: PrinterLink) {
        candidate = nil
        trying = nil
        printers = PrinterBook.add(printers, link.choice)
        links[link.id] = link
        save()
        log.info("Added \(link.choice.name, privacy: .public) (\(link.choice.profile.label, privacy: .public)); \(self.printers.count) printers")
    }

    func candidateFailed(_ link: PrinterLink) {
        guard candidate === link else { return }
        candidate = nil
        trying = nil
    }

    func becameReady(_ id: UUID) {
        if !scanning, !bluetoothEnabled.contains(where: { links[$0.id] == nil }) { central?.stopScan() }
        onReady?(id)
    }

    // MARK: MYSELF

    /// A found printer is clearly one: its name is a model the app knows or
    /// it advertises a printer service. A network host is one when it
    /// answered the ESC/POS status probe or a `GS I` question.
    nonisolated static func isClearlyPrinter(_ f: Found) -> Bool { f.match.rank <= .service }
    nonisolated static func isClearlyPrinter(_ p: NetPrinter.Probe) -> Bool { p.answers }

    /// Adds a printer found nearby, switched off, so it prints the one fax
    /// it is picked for and none received. A Bluetooth printer is added
    /// once it connects and answers, as from ADD MACHINE.
    func addNearby(_ n: NearbyPrinter) async throws -> UUID {
        let id: UUID
        switch n.source {
        case .network(let address):
            guard let probe = netFound.first(where: { $0.address == address }) else { throw PrinterError.noPrinterAtAddress }
            id = addNetwork(probe)
        case .bluetooth(let uuid):
            if printer(uuid) == nil {
                guard let f = found.first(where: { $0.id == uuid }) else { throw PrinterError.didNotConnect }
                choose(f)
                guard trying == uuid else { throw PrinterError.didNotConnect }
                while trying == uuid { try await Task.sleep(for: .milliseconds(100)) }
                guard printer(uuid) != nil else { throw PrinterError.didNotConnect }
            }
            id = uuid
        }
        // Off, not the default: received faxes do not print on it.
        if !isDefault(id) { update(id) { $0.enabled = false } }
        log.info("Added \(self.printer(id)?.name ?? "-", privacy: .public) from MYSELF, off")
        return id
    }

    /// Prints one job on a printer whether it is on or off. A Bluetooth
    /// printer that is off is connected for the job and let go after it.
    func printOnce(_ rows: PrintRows, on id: UUID) async throws {
        // One that never connects sent nothing, whatever its last job sent.
        sent[id] = .nothing
        guard let choice = printer(id) else { throw PrinterError.notChosen }
        if choice.isNetwork || links[id] != nil { return try await print(rows, on: id) }
        try await connectOnce(id)
        defer {
            if printer(id)?.enabled == false {
                links[id]?.drop()
                links[id] = nil
                statuses[id] = .idle
            }
        }
        try await print(rows, on: id)
    }

    /// Connects to a printer that is off and waits until it answers, for
    /// at most 15 s.
    private func connectOnce(_ id: UUID) async throws {
        activate()
        for _ in 0..<50 where radio == .unknown { try await Task.sleep(for: .milliseconds(100)) }
        guard let central, radio == .on else { throw PrinterError.noBluetooth }
        guard let choice = printer(id),
              let p = central.retrievePeripherals(withIdentifiers: [id]).first ?? seen[id] else { throw PrinterError.didNotConnect }
        seen[id] = p
        let link = PrinterLink(service: self, choice: choice, peripheral: p, central: central, pending: false)
        links[id] = link
        link.connect(timeout: 12)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            guard links[id] === link else { throw PrinterError.didNotConnect }
            if status(of: id) == .ready { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        link.drop()
        links[id] = nil
        throw PrinterError.didNotConnect
    }

    // MARK: Printing

    /// Prints one job on a printer, after any before it there. Throws when
    /// the printer is not connected rather than waiting for it.
    func print(_ rows: PrintRows, on id: UUID) async throws {
        sent[id] = .nothing
        if let p = printer(id), p.isNetwork { return try await printNetwork(rows, on: id) }
        guard radio == .on else { throw PrinterError.noBluetooth }
        guard printer(id) != nil else { throw PrinterError.notChosen }
        guard let link = links[id] else { throw PrinterError.notConnected }
        try await link.print(rows)
    }

    #if DEBUG
    /// Sends `job` as it is to a printer: the buffer test. Returns the
    /// seconds the bytes took to send.
    func sendRaw(_ job: [UInt8], on id: UUID) async throws -> Double {
        guard let choice = printer(id) else { throw PrinterError.notChosen }
        if choice.isNetwork {
            guard let a = choice.address.flatMap(NetPrinter.parseAddress) else { throw PrinterError.notAnAddress }
            let start = Date()
            _ = try await NetPrinter.sendJob(host: a.host, port: a.port, job: job, xon: choice.profile.xonXoff)
            return Date().timeIntervalSince(start)
        }
        guard radio == .on else { throw PrinterError.noBluetooth }
        guard let link = links[id] else { throw PrinterError.notConnected }
        return try await link.sendRaw(job)
    }
    #endif

    // MARK: Connection

    /// Connects to each printer that is on whenever it is in range.
    private func reconnectAll() {
        for p in bluetoothEnabled where links[p.id] == nil { reconnect(p.id) }
    }

    func reconnect(_ id: UUID) {
        if printer(id)?.isNetwork == true { return checkNetwork(id) }
        guard let central, radio == .on, let choice = printer(id), choice.enabled, links[id] == nil else { return }
        if let p = central.retrievePeripherals(withIdentifiers: [id]).first ?? seen[id] {
            seen[id] = p
            let link = PrinterLink(service: self, choice: choice, peripheral: p, central: central, pending: false)
            links[id] = link
            link.connect(timeout: nil)
        } else {
            statuses[id] = .waiting
            central.scanForPeripherals(withServices: nil)
        }
    }

    /// A link that failed is let go of; a printer that is on is tried again
    /// when it next comes in range, after 5 s; the wait runs in the
    /// background too.
    func linkFailed(_ link: PrinterLink, _ error: PrinterError) {
        if link.pending {
            candidateFailed(link)
            return
        }
        guard links[link.id] === link else { return }
        links[link.id] = nil
        let id = link.id
        let work = BackgroundWork("Printer retry")
        work.begin()
        Task { [weak self] in
            defer { work.end() }
            try? await Task.sleep(for: .seconds(5))
            self?.reconnect(id)
        }
    }

    // MARK: Network printers

    /// Asks each network printer that is on for its status.
    func checkNetworkPrinters() {
        for p in printers where p.isNetwork && p.enabled { checkNetwork(p.id) }
    }

    /// DLE EOT 1 on its own connection: ONLINE is ready (and its unprinted
    /// faxes go), OFFLINE failed, no answer to anything not a receipt
    /// printer (its faxes wait), no connection waiting.
    func checkNetwork(_ id: UUID) {
        guard let p = printer(id), p.isNetwork, let a = p.address.flatMap(NetPrinter.parseAddress) else { return }
        if case .printing = status(of: id) { return }
        statuses[id] = .connecting
        Task { [weak self] in
            do {
                let probe = try await NetPrinter.probe(host: a.host, port: a.port)
                guard let self, self.printer(id) != nil else { return }
                self.localNetworkDenied = false
                if probe.status == .offline {
                    self.statuses[id] = .failed("OFFLINE")
                } else if !probe.answers {
                    self.statuses[id] = .failed(Self.notReceiptPrinterStatus)
                } else {
                    self.reidentify(id, maker: probe.maker, model: probe.model)
                    self.statuses[id] = .ready
                    self.onReady?(id)
                }
            } catch {
                guard let self, self.printer(id) != nil else { return }
                if case .printing = self.status(of: id) { return }
                if (error as? PrinterError) == .localNetworkDenied { self.localNetworkDenied = true }
                self.statuses[id] = (error as? PrinterError) == .localNetworkDenied
                    ? .failed("LOCAL NETWORK NOT ALLOWED") : .waiting
            }
        }
    }

    /// A network printer whose `GS I` answer names another model than it was
    /// saved as (an older build saved a network TM-m30III as the NT-861)
    /// takes that model and its name: see `PrinterBook.reidentify`. Asked
    /// on connect, never per job.
    func reidentify(_ id: UUID, maker: String?, model: String?) {
        guard let saved = printer(id), let next = PrinterBook.reidentify(saved, maker: maker, model: model) else { return }
        update(id) { $0 = next }
        log.info("Network printer \(saved.address ?? "-", privacy: .public) answered \(maker ?? "-", privacy: .public) \(model ?? "-", privacy: .public): was \(saved.profile.label, privacy: .public) (\(saved.name, privacy: .public)), now \(next.profile.label, privacy: .public) (\(next.name, privacy: .public)); STORE THEN PRINT \(next.storeBands ? "on" : "off", privacy: .public)")
    }

    /// One job on a network printer, after any before it there: a new
    /// connection, the status, the job.
    private func printNetwork(_ rows: PrintRows, on id: UUID) async throws {
        let previous = netQueues[id]
        let job = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { throw PrinterError.notChosen }
            try await self.runNetwork(rows, on: id)
        }
        netQueues[id] = Task { _ = try? await job.value }
        try await job.value
    }

    private func runNetwork(_ rows: PrintRows, on id: UUID) async throws {
        guard let choice = printer(id) else { throw PrinterError.notChosen }
        guard let a = choice.address.flatMap(NetPrinter.parseAddress) else { throw PrinterError.notAnAddress }
        let profile = choice.profile
        let storeBands = choice.storeBands
        let rotate = choice.rotate
        let cut = choice.cut
        let beep = choice.beep
        let job = await Task.detached(priority: .userInitiated) {
            rows.escPosJob(for: profile, storeBands: storeBands, rotate: rotate, cut: cut, beep: beep)
        }.value
        statuses[id] = .printing
        let start = Date()
        let finish = cutShort.contains(id)
        do {
            cutShort.insert(id)
            _ = try await NetPrinter.sendJob(host: a.host, port: a.port, job: (finish ? RasterJobs.finishCutShort : []) + job, xon: profile.xonXoff,
                                             onJob: { [weak self] in await self?.setSent(id, .part) })
            sent[id] = .all
            cutShort.remove(id)
        } catch {
            let e = (error as? PrinterError) ?? .disconnected
            if e == .localNetworkDenied { localNetworkDenied = true }
            statuses[id] = switch e {
            case .notReady: .failed("OFFLINE")
            case .localNetworkDenied: .failed("LOCAL NETWORK NOT ALLOWED")
            case .notReceiptPrinter: .failed(Self.notReceiptPrinterStatus)
            default: .waiting
            }
            log.error("Network job on \(choice.name, privacy: .public) failed: \(String(describing: e), privacy: .public)")
            throw e
        }
        localNetworkDenied = false
        statuses[id] = .ready
        let encoding = RasterJobs.encoding(for: profile, storeBands: storeBands)
        log.info("\(jobLine(name: choice.name, bytes: job.count, rows: rows.height, encoding: encoding.rawValue, path: NetPrinter.pathLabel, seconds: Date().timeIntervalSince(start)), privacy: .public)")
    }

    /// Searches this phone's Wi-Fi /24 for TCP 9100. False with no IPv4
    /// address to search from.
    /// `only` (debug builds) searches just those hosts, on `port`.
    @discardableResult
    func searchNetwork(only: [String]? = nil, port: UInt16 = NetPrinter.port) -> Bool {
        stopNetworkSearch()
        let hosts: [String]
        if let only {
            hosts = only
        } else {
            guard let own = NetPrinter.localIPv4() else { return false }
            hosts = NetPrinter.subnetHosts(own)
        }
        guard !hosts.isEmpty else { return false }
        netFound = []
        netSearching = true
        log.info("Searching \(hosts.count) addresses for port 9100")
        netSearch = Task { [weak self] in
            do {
                let all = try await NetPrinter.search(hosts, port: port) { probe in
                    await MainActor.run {
                        guard let self else { return }
                        self.netFound = (self.netFound + [probe]).sorted { NetPrinter.sortKey($0.host) < NetPrinter.sortKey($1.host) }
                    }
                }
                self?.log.info("Network search found \(all.count)")
                self?.localNetworkDenied = false
            } catch {
                if (error as? PrinterError) == .localNetworkDenied { self?.localNetworkDenied = true }
            }
            self?.netSearching = false
        }
        return true
    }

    func stopNetworkSearch() {
        netSearch?.cancel()
        netSearch = nil
        netSearching = false
    }

    /// The status of a network printer that answers nothing.
    nonisolated static let notReceiptPrinterStatus = "NOT A RECEIPT PRINTER"

    /// Asks what is at an address typed in. Throws `standardPrinter` when it
    /// says over IPP it is one, `notReceiptPrinter` when it connects but
    /// answers nothing.
    func probe(_ text: String, ippPort: UInt16 = Ipp.port) async throws -> NetPrinter.Probe {
        guard let a = NetPrinter.parseAddress(text) else { throw PrinterError.notAnAddress }
        do {
            let p = try await NetPrinter.probe(host: a.host, port: a.port, ippPort: ippPort)
            localNetworkDenied = false
            if let standard = p.standard { throw PrinterError.standardPrinter(standard) }
            guard p.answers else { throw PrinterError.notReceiptPrinter }
            return p
        } catch {
            if (error as? PrinterError) == .localNetworkDenied { localNetworkDenied = true }
            throw error
        }
    }

    /// Adds a network printer, on, and checks it.
    @discardableResult
    func addNetwork(_ probe: NetPrinter.Probe) -> UUID {
        if let same = printers.first(where: { $0.isNetwork && $0.address == probe.address }) { return same.id }
        let choice = PrinterChoice(id: UUID(), name: NetPrinter.name(for: probe.profile), profile: probe.profile,
                                   dialect: .escpos, transport: .network, address: probe.address)
        printers = PrinterBook.add(printers, choice)
        save()
        statuses[choice.id] = probe.status == .offline ? .failed("OFFLINE") : .ready
        log.info("Added \(choice.name, privacy: .public) at \(probe.address, privacy: .public) (\(probe.maker ?? "-", privacy: .public) \(probe.model ?? "-", privacy: .public)); \(self.printers.count) printers")
        if probe.status != .offline { onReady?(choice.id) }
        return choice.id
    }

    /// Changes a network printer's address; false when it is not an address
    /// or another printer has it.
    func setAddress(_ id: UUID, _ text: String) -> Bool {
        guard let a = NetPrinter.parseAddress(text) else { return false }
        let address = NetPrinter.formatAddress(host: a.host, port: a.port)
        if printers.contains(where: { $0.id != id && $0.isNetwork && $0.address == address }) { return false }
        update(id) { $0.address = address }
        checkNetwork(id)
        return true
    }

    func link(for peripheral: CBPeripheral) -> PrinterLink? {
        if let c = candidate, c.peripheral === peripheral { return c }
        if let l = links[peripheral.identifier], l.peripheral === peripheral { return l }
        return nil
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
            for l in links.values { l.resume() }
            reconnectAll()
            if wantScan { scan() }
        } else {
            for l in links.values { l.drop() }
            links = [:]
            candidate?.drop()
            candidate = nil
            trying = nil
            scanning = false
            // Network printers do not need Bluetooth.
            statuses = statuses.filter { id, _ in printer(id)?.isNetwork == true }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        seen[id] = peripheral
        let named = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let uuids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        let match = PrinterMatch(name: named, advertisesService: uuids.contains(where: Self.allServices.contains))
        let added = printer(id) != nil
        // The scan is unfiltered: nameless devices that look like nothing are left out.
        if scanning, !added, match.likely || !(named ?? "").isEmpty, !found.contains(where: { $0.id == id }) {
            let name = named.flatMap { $0.isEmpty ? nil : $0 } ?? "PRINTER"
            found.append(Found(id: id, name: name, match: match))
            found.sort(by: Self.listOrder)
            log.info("Found \(name, privacy: .public), \(String(describing: match.rank), privacy: .public)")
        }
        if added, links[id] == nil { reconnect(id) }
    }

    /// iOS relaunched the app for a Bluetooth event: take back each printer
    /// that is on, connected or with its connect still pending.
    /// `centralManagerDidUpdateState` follows and resumes them.
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        let plan = Self.restore(printers: enabled.map(\.id), restored: restored.map { ($0.identifier, $0.state) })
        log.info("Restored \(restored.count) peripherals; adopting \(plan.adopt.count)")
        toRelease = restored.filter { plan.release.contains($0.identifier) }
        for id in plan.adopt {
            guard let p = restored.first(where: { $0.identifier == id }), let choice = printer(id) else { continue }
            seen[id] = p
            links[id] = PrinterLink(service: self, choice: choice, peripheral: p, central: central, pending: false, restored: true)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        link(for: peripheral)?.didConnect()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        link(for: peripheral)?.fail(.didNotConnect)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        link(for: peripheral)?.didDisconnect()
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
    /// `looksLikePrinter`. `AiPrint-####` is NEWISION's sticker printer,
    /// which speaks the cat protocol.
    nonisolated static func looksLikePrinter(_ name: String?) -> Bool {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        let n = name.lowercased()
        return ["printer", "ctp", "coreprint", "core print", "yhk", "aiprint"].contains { n.contains($0) }
            || CatProtocol.Profile(name: name) != .ctp500
    }

    /// What to do with the peripherals iOS hands back on a restore.
    struct Restore: Equatable {
        /// Printers that are on, connected or connecting, to take back.
        var adopt: [UUID] = []
        /// Peripherals that are not a printer that is on, to let go of.
        var release: [UUID] = []
    }

    /// Each printer that is on is taken back when connected or connecting
    /// (its pending connect carries on); disconnected, it gets a fresh
    /// standing connect instead. Anything else, or everything when no
    /// printer is on, is let go of.
    static func restore(printers: [UUID], restored: [(id: UUID, state: CBPeripheralState)]) -> Restore {
        var plan = Restore()
        for (id, state) in restored {
            if printers.contains(id) {
                if state == .connected || state == .connecting { plan.adopt.append(id) }
            } else if state != .disconnected {
                plan.release.append(id)
            }
        }
        return plan
    }

    /// Known models first, then printer services, then printer names, then
    /// everything else; by name within each.
    static func listOrder(_ a: Found, _ b: Found) -> Bool {
        if a.match.rank != b.match.rank { return a.match.rank < b.match.rank }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}

/// How a device found nearby ranks in ADD MACHINE's list, and the model it is
/// added as. The Android app's `PrinterMatch` is the same rule.
struct PrinterMatch: Equatable, Sendable {
    enum Rank: Int, Comparable, Sendable {
        /// Its name is a model the app knows: P1, M02 family, NT-861, CTP500.
        case model
        /// It advertises a printer service the app speaks.
        case service
        /// It has a printer's name, and no known model or service.
        case name
        /// Anything else, listed under OTHER DEVICES.
        case other

        static func < (a: Rank, b: Rank) -> Bool { a.rawValue < b.rawValue }
    }

    var rank: Rank
    var profile: CatProtocol.Profile

    static let other = PrinterMatch(rank: .other, profile: .ctp500)

    /// Names a CTP500 advertises: its model, and `Stone Printer` (Nicholas's
    /// unit, docs/plans/2026-12-12-receipt-printers.md).
    static let ctp500Names = ["CTP500", "STONE PRINTER"]

    init(rank: Rank, profile: CatProtocol.Profile) {
        self.rank = rank
        self.profile = profile
    }

    init(name: String?, advertisesService: Bool) {
        let profile = CatProtocol.Profile(name: name ?? "")
        let n = (name ?? "").uppercased().replacingOccurrences(of: "-", with: "")
        if profile != .ctp500 || Self.ctp500Names.contains(where: n.contains) {
            self.init(rank: .model, profile: profile)
        } else if advertisesService {
            self.init(rank: .service, profile: profile)
        } else if PrinterService.looksLikePrinter(name) {
            self.init(rank: .name, profile: profile)
        } else {
            self = .other
        }
    }

    var likely: Bool { rank != .other }

    /// Under the name in the list: the model, or for a likely printer of no
    /// known model, the model it prints as.
    var caption: String? {
        switch rank {
        case .model: profile.label
        case .service, .name: "PRINTS AS \(profile.label)"
        case .other: nil
        }
    }
}


extension PrinterService {
    /// Chunk size for acknowledged writes: what iOS allows for one write, at
    /// most 512 bytes.
    nonisolated static func ackedChunk(max allowed: Int) -> Int { Swift.max(20, Swift.min(512, allowed)) }
    static let ackedInFlight = 3
    static let ackTimeout = 10.0
}

/// One printer's connection: its peripheral, link, dialect, flow control
/// and job queue. The peripheral's delegate.
@MainActor
final class PrinterLink: NSObject {
    let id: UUID
    private(set) var choice: PrinterChoice
    let peripheral: CBPeripheral
    /// Being checked before it is added.
    private(set) var pending: Bool
    private weak var service: PrinterService?
    private let central: CBCentralManager

    private var writer: CBCharacteristic?
    private var notifier: CBCharacteristic?
    private var isUart = false
    /// Reached through an ESC/POS-only service, or ESC/POS over the UART.
    private var isEscPosLink = false
    private var dialect: PrinterDialect?
    private var servicesLeft = 0
    private var inbox: [UInt8] = []
    private var paused = false
    private var lastState: CatProtocol.State?
    private var stateReplies = 0
    private var writeAcks = 0
    private var writeFailed = false
    private var roomWaiters: [CheckedContinuation<Void, Never>] = []
    private var connectTimeout: Task<Void, Never>?
    private var detectTask: Task<Void, Never>?
    private var queue: Task<Void, Never>?
    private var dropped = false
    /// Keeps the app running from a connect until the printer answers, so a
    /// connect that wakes a suspended app gets as far as printing.
    private let linkWork: BackgroundWork

    private var log: Logger { service?.log ?? Logger(subsystem: Log.subsystem, category: "printer") }

    init(service: PrinterService, choice: PrinterChoice, peripheral: CBPeripheral, central: CBCentralManager,
         pending: Bool, restored: Bool = false) {
        self.id = choice.id
        self.choice = choice
        self.peripheral = peripheral
        self.pending = pending
        self.service = service
        self.central = central
        self.linkWork = BackgroundWork("Printer link \(choice.name)")
        super.init()
        peripheral.delegate = self
        if restored {
            setStatus(peripheral.state == .connected ? .connecting : .waiting)
            if peripheral.state == .connected { linkWork.begin() }
        }
    }

    private func setStatus(_ s: PrinterService.Status) {
        guard !dropped else { return }
        service?.setStatus(id, s)
    }

    private var status: PrinterService.Status { service?.status(of: id) ?? .idle }

    func connect(timeout: Double?) {
        setStatus(timeout == nil ? .waiting : .connecting)
        central.connect(peripheral)
        connectTimeout?.cancel()
        if let timeout {
            connectTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled, let self, self.status != .ready else { return }
                self.fail(.didNotConnect)
            }
        }
    }

    /// Picks up the printer where Bluetooth left it: linked if connected,
    /// left to its pending connect if connecting, asked for again otherwise.
    func resume() {
        switch peripheral.state {
        case .connected:
            if writer == nil { linked() }
        case .connecting:
            setStatus(.waiting)
        default:
            connect(timeout: nil)
        }
    }

    /// Lets go of the printer without forgetting it.
    func drop() {
        connectTimeout?.cancel()
        detectTask?.cancel()
        central.cancelPeripheralConnection(peripheral)
        reset()
        dropped = true
        wakeRoomWaiters()
        linkWork.end()
    }

    private func reset() {
        writer = nil
        notifier = nil
        isUart = false
        isEscPosLink = false
        dialect = nil
        inbox = []
        paused = false
    }

    func didConnect() {
        log.info("Connected to \(self.choice.name, privacy: .public)")
        linked()
    }

    func didDisconnect() {
        log.info("\(self.choice.name, privacy: .public) disconnected")
        if pending { return fail(.didNotConnect) }
        service?.setRSSI(id, nil)
        reset()
        linkWork.end()
        // Wait for it to come back; iOS keeps the connect pending.
        if service?.radio == .on, service?.printer(id)?.enabled == true {
            connect(timeout: nil)
        } else {
            setStatus(.idle)
        }
    }

    /// Connected (or restored connected): find its link, then its dialect.
    private func linked() {
        linkWork.begin()
        setStatus(.connecting)
        reset()
        peripheral.discoverServices(PrinterService.allServices)
    }

    func fail(_ error: PrinterError) {
        log.error("\(self.choice.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        connectTimeout?.cancel()
        detectTask?.cancel()
        central.cancelPeripheralConnection(peripheral)
        reset()
        linkWork.end()
        setStatus(.failed(error.localizedDescription))
        if pending { setStatus(.idle) }
        dropped = true
        wakeRoomWaiters()
        service?.linkFailed(self, error)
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
            if uart, self.peripheral.state == .connected {
                self.becameReady(.escpos)
            } else {
                self.fail(.noAnswer)
            }
        }
    }

    private func becameReady(_ dialect: PrinterDialect) {
        connectTimeout?.cancel()
        self.dialect = dialect
        choice.dialect = dialect
        if pending {
            pending = false
            service?.added(self)
        } else if service?.printer(id)?.dialect != dialect {
            service?.update(id) { $0.dialect = dialect }
        }
        setStatus(.ready)
        peripheral.readRSSI()
        log.info("Printer ready: \(self.choice.name, privacy: .public), \(self.choice.profile.rawValue, privacy: .public), \(dialect.label, privacy: .public)\(self.isUart ? " over ISSC" : "", privacy: .public)")
        service?.becameReady(id)
        // onReady takes its own background time for the printing.
        linkWork.end()
    }

    // MARK: Printing

    /// Prints one job, after any before it on this printer.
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
        guard status == .ready, let w = writer, peripheral.state == .connected else { throw PrinterError.notConnected }
        let p = peripheral
        let current = service?.printer(id) ?? choice
        let profile = current.profile
        setStatus(.printing)
        defer { if status == .printing { setStatus(.ready) } }
        if dialect == .escpos { return try await runEscPos(rows, to: p, via: w, choice: current) }
        // Out of paper or an open lid would swallow the job without a word.
        if let state = await askState(timeout: 1.5), state.blocking { throw PrinterError.notReady }
        let rotate = current.rotate
        let job = await Task.detached(priority: .userInitiated) { (rotate ? rows.rotated() : rows).job(for: profile) }.value
        let before = stateReplies
        let start = Date()
        service?.setSent(id, .part)
        try await sendPaced(job, to: p, via: w, profile: profile)
        service?.setSent(id, .all)
        peripheral.readRSSI()
        log.info("\(jobLine(name: current.name, bytes: job.count, rows: rows.height, encoding: RasterJobs.Encoding.legacy.rawValue, path: PrinterPacing.paced.label, seconds: Date().timeIntervalSince(start)), privacy: .public)")
        // The job ends with a state request (after A8 on the P1), answered
        // when the printer gets there.
        let limit = 8 + Double(rows.height + 96) * 0.025
        guard await waitForState(after: before, timeout: limit) else { throw PrinterError.unconfirmed }
        if lastState?.blocking == true { throw PrinterError.notReady }
        log.info("Printed \(rows.height) rows")
    }

    /// ESC/POS says nothing back: the job counts as printed once every byte
    /// is written.
    private func runEscPos(_ rows: PrintRows, to p: CBPeripheral, via w: CBCharacteristic, choice: PrinterChoice) async throws {
        let profile = choice.profile
        let storeBands = choice.storeBands
        let rotate = choice.rotate
        let cut = choice.cut
        let beep = choice.beep
        let job = await Task.detached(priority: .userInitiated) {
            rows.escPosJob(for: profile, storeBands: storeBands, rotate: rotate, cut: cut, beep: beep)
        }.value
        let pacing = PrinterPacing.choose(profile: profile, withoutResponse: w.properties.contains(.writeWithoutResponse),
                                          withResponse: w.properties.contains(.write), escPosLink: true)
        let start = Date()
        let finish = service?.cutShort.contains(id) == true
        if finish { log.info("Finishing a job cut short on \(choice.name, privacy: .public)") }
        let bytes = (finish ? RasterJobs.finishCutShort : []) + job
        service?.cutShort.insert(id)
        service?.setSent(id, .part)
        switch pacing {
        case .fast: try await sendFast(bytes, to: p, via: w, xon: profile.xonXoff)
        case .acknowledged: try await sendAcknowledged(bytes, to: p, via: w, profile: profile)
        case .paced: try await sendPaced(bytes, to: p, via: w, profile: .ctp500, flow: false)
        }
        service?.cutShort.remove(id)
        service?.setSent(id, .all)
        peripheral.readRSSI()
        let encoding = RasterJobs.encoding(for: profile, storeBands: storeBands)
        log.info("\(jobLine(name: choice.name, bytes: job.count, rows: rows.height, encoding: encoding.rawValue, path: pacing.label, seconds: Date().timeIntervalSince(start)), privacy: .public)")
    }

    #if DEBUG
    /// Sends `job` as it is, after any job before it on this printer, the
    /// way an ESC/POS fax is sent. Returns the seconds the bytes took.
    /// Debug builds: the buffer test.
    func sendRaw(_ job: [UInt8]) async throws -> Double {
        let previous = queue
        let task = Task { @MainActor () throws -> Double in
            await previous?.value
            guard self.status == .ready, self.dialect == .escpos, let w = self.writer, self.peripheral.state == .connected else {
                throw PrinterError.notConnected
            }
            let p = self.peripheral
            let current = self.service?.printer(self.id) ?? self.choice
            self.setStatus(.printing)
            defer { if self.status == .printing { self.setStatus(.ready) } }
            let pacing = PrinterPacing.choose(profile: current.profile, withoutResponse: w.properties.contains(.writeWithoutResponse),
                                              withResponse: w.properties.contains(.write), escPosLink: true)
            let start = Date()
            switch pacing {
            case .fast: try await self.sendFast(job, to: p, via: w, xon: current.profile.xonXoff)
            case .acknowledged: try await self.sendAcknowledged(job, to: p, via: w, profile: current.profile)
            case .paced: try await self.sendPaced(job, to: p, via: w, profile: .ctp500, flow: false)
            }
            let seconds = Date().timeIntervalSince(start)
            self.log.info("Buffer test on \(current.name, privacy: .public): \(job.count) bytes, \(pacing.label, privacy: .public), \(seconds, format: .fixed(precision: 2)) s")
            return seconds
        }
        queue = Task { _ = try? await task.value }
        return try await task.value
    }
    #endif

    /// Write without response as fast as iOS takes it, in
    /// `maximumWriteValueLength(for: .withoutResponse)` pieces: while
    /// `canSendWriteWithoutResponse`, else waiting for
    /// `peripheralIsReady(toSendWriteWithoutResponse:)`. No pause of our
    /// own; with `xon`, the printer's XOFF holds sending until its XON.
    private func sendFast(_ bytes: [UInt8], to p: CBPeripheral, via w: CBCharacteristic, xon: Bool) async throws {
        let chunk = max(20, p.maximumWriteValueLength(for: .withoutResponse))
        paused = false
        var i = 0
        var stalledSince: Date?
        while i < bytes.count {
            guard p.state == .connected, !dropped else { throw PrinterError.disconnected }
            if (xon && paused) || !p.canSendWriteWithoutResponse {
                let since = stalledSince ?? Date()
                stalledSince = since
                guard Date().timeIntervalSince(since) < 20 else { throw PrinterError.stalled }
                if xon && paused {
                    try await Task.sleep(for: .milliseconds(5))
                } else {
                    await waitForRoom()
                }
                continue
            }
            stalledSince = nil
            let n = min(chunk, bytes.count - i)
            p.writeValue(Data(bytes[i..<(i + n)]), for: w, type: .withoutResponse)
            i += n
            // Let the main actor run callbacks now and then.
            if i % (chunk * 16) < n { await Task.yield() }
        }
    }

    private func waitForRoom() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            roomWaiters.append(c)
            // In case iOS does not call back: look again soon.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                self?.wakeRoomWaiters()
            }
        }
    }

    private func wakeRoomWaiters() {
        let waiters = roomWaiters
        roomWaiters = []
        for w in waiters { w.resume() }
    }

    /// ESC/POS has no flow control, and a write without response can be
    /// dropped by a printer's Bluetooth module when its buffer to the
    /// printer is full, which leaves the printer waiting for the rest of an
    /// image. A write with response is held until the module takes it, so the
    /// module sets the pace. A few writes are kept in flight, with no pacing
    /// of our own. The NT-861 gets writes of one packet each, since iOS
    /// splits a longer one into a queued write, and its XOFF holds sending
    /// until its XON.
    private func sendAcknowledged(_ bytes: [UInt8], to p: CBPeripheral, via w: CBCharacteristic,
                                  profile: CatProtocol.Profile) async throws {
        let onePacket = profile == .nt861
        let chunk = PrinterService.ackedChunk(max: p.maximumWriteValueLength(for: onePacket ? .withoutResponse : .withResponse))
        let xon = onePacket && profile.xonXoff
        if xon { paused = false }
        var pausedFor = 0.0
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
            if xon, paused, i < bytes.count {
                guard pausedFor < 20 else { throw PrinterError.stalled }
                try await Task.sleep(for: .milliseconds(5))
                pausedFor += 0.005
                continue
            }
            pausedFor = 0
            if i < bytes.count, sent - (writeAcks - start) < PrinterService.ackedInFlight {
                let n = min(chunk, bytes.count - i)
                p.writeValue(Data(bytes[i..<(i + n)]), for: w, type: .withResponse)
                i += n
                sent += 1
                waited = 0
                continue
            }
            guard waited < PrinterService.ackTimeout else {
                log.error("No acknowledgement near byte \(i) of \(bytes.count)")
                throw PrinterError.stalled
            }
            let acks = writeAcks
            try await Task.sleep(for: .milliseconds(2))
            waited = writeAcks == acks ? waited + 0.002 : 0
        }
    }

    /// The CTP500 and P1's path, unchanged: write without response at the
    /// reference's rate, or 180 bytes 4 ms apart on the P1, holding off while
    /// the cat dialect says pause.
    private func sendPaced(_ bytes: [UInt8], to p: CBPeripheral, via w: CBCharacteristic,
                           profile: CatProtocol.Profile, flow: Bool = true) async throws {
        let mtu = max(20, p.maximumWriteValueLength(for: .withoutResponse))
        let chunk = profile == .p1 ? min(PrinterService.p1Chunk, mtu) : mtu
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
            case .p1: try await Task.sleep(for: PrinterService.p1Gap)
            default: try await Task.sleep(for: .seconds(Double(n) / PrinterService.bytesPerSecond))
            }
        }
    }

    /// Asks for the printer's state; nil when it does not answer in time.
    private func askState(timeout: Double) async -> CatProtocol.State? {
        guard let w = writer, peripheral.state == .connected else { return nil }
        let before = stateReplies
        peripheral.writeValue(Data(CatProtocol.stateRequest()), for: w, type: .withoutResponse)
        return await waitForState(after: before, timeout: timeout) ? lastState : nil
    }

    private func waitForState(after count: Int, timeout: Double) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while stateReplies == count {
            guard Date() < end, peripheral.state == .connected else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    private func received(_ data: Data) {
        if isEscPosLink {
            // ESC/POS-only printers' replies (Phomemo's 1A …) are not cat
            // packets; the NT-861's XON and XOFF hold sending.
            if choice.profile.xonXoff, let pause = xonXoff([UInt8](data)) {
                paused = pause
                log.debug("Flow: \(pause ? "XOFF" : "XON", privacy: .public)")
            }
            return
        }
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

extension PrinterLink: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        // 127 is CoreBluetooth's "not available".
        guard error == nil, RSSI.intValue != 127 else { return }
        service?.setRSSI(id, RSSI.intValue)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = (peripheral.services ?? []).filter { PrinterService.allServices.contains($0.uuid) }
        log.info("Services: \(services.map(\.uuid.uuidString).joined(separator: ", "), privacy: .public)")
        guard error == nil, !services.isEmpty else { return fail(.noService) }
        servicesLeft = services.count
        for service in services {
            let ids: [CBUUID] = if service.uuid == PrinterService.uartService {
                [PrinterService.uartWriteID, PrinterService.uartNotifyID]
            } else if let known = PrinterService.escPosServices.first(where: { $0.service == service.uuid }) {
                [known.write] + (known.notify.map { [$0] } ?? [])
            } else {
                [PrinterService.writeID, PrinterService.notifyID]
            }
            peripheral.discoverCharacteristics(ids, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        servicesLeft -= 1
        guard servicesLeft == 0 else { return }
        let services = (peripheral.services ?? []).filter { PrinterService.allServices.contains($0.uuid) }
        let found = services.map { ($0.uuid, $0.characteristics ?? []) }
        let profile = choice.profile
        // A printer that speaks only ESC/POS is not asked in the cat dialect:
        // its own service first, else the ISSC UART.
        if profile.escPosOnly || PrinterService.pick(in: found) == nil, let link = PrinterService.pickEscPos(in: found) {
            writer = link.write
            notifier = link.notify
            isEscPosLink = true
            log.info("Writing ESC/POS to \(link.write.uuid.uuidString, privacy: .public), MTU \(peripheral.maximumWriteValueLength(for: .withoutResponse)), properties \(link.write.properties.rawValue)")
            if let n = link.notify, !n.isNotifying { peripheral.setNotifyValue(true, for: n) }
            return becameReady(.escpos)
        }
        guard let link = PrinterService.pick(in: found) else { return fail(.noService) }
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
        guard characteristic.uuid == notifier?.uuid, !isEscPosLink else { return }
        guard error == nil, characteristic.isNotifying else { return fail(.noService) }
        detect()
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            log.error("Write failed: \(error.localizedDescription, privacy: .public)")
            writeFailed = true
        }
        writeAcks += 1
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        wakeRoomWaiters()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        received(value)
    }
}
