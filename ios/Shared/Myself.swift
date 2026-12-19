import Foundation

// MYSELF as a list of devices (docs/plans/2026-12-19-print-to-myself.md,
// decisions 2 and 3): this phone (ON SCREEN and its printers), the account's
// other machines, and printers nearby.

/// One of the account's other machines, as `GET /api/v1/account/machines`
/// lists it.
struct OwnMachine: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var name: String
    /// `phone` or `bridge`.
    var kind: String
    var number: String
    /// When it last polled, an ISO date; absent until it has.
    var seen: String?

    var kindLabel: String {
        switch kind {
        case "phone": "PHONE"
        case "bridge": "BRIDGE"
        default: kind.uppercased()
        }
    }
}

/// A printer saved on this phone, as the app writes it to the app group for
/// the share extension, which cannot read the app's own settings.
struct LocalPrinter: Codable, Sendable, Hashable, Identifiable {
    var id: UUID
    var name: String
    var enabled: Bool
    /// A network printer's `host:port`; nil for Bluetooth.
    var address: String?
}

/// A printer found while the device list is open, not yet in MACHINES.
struct NearbyPrinter: Hashable, Sendable, Identifiable {
    enum Source: Hashable, Sendable {
        /// The peripheral's identifier, which becomes the printer's ID.
        case bluetooth(UUID)
        /// `host:port` of a host that answered the ESC/POS status probe.
        case network(String)
    }

    var source: Source
    var name: String
    /// The model it prints as, or its address.
    var detail: String?

    var id: String {
        switch source {
        case .bluetooth(let u): "bt:" + u.uuidString
        case .network(let a): "net:" + a
        }
    }
}

/// A device picked under MYSELF: the TO of the fax.
enum MyselfDevice: Hashable, Sendable, Identifiable {
    /// Kept on this phone's roll, not printed.
    case onScreen
    /// A printer in MACHINES, on or off.
    case printer(LocalPrinter)
    /// Another machine of the account, sent to through the server.
    case machine(OwnMachine)
    /// A printer nearby, added switched off when printed to.
    case nearby(NearbyPrinter)

    var id: String {
        switch self {
        case .onScreen: "on-screen"
        case .printer(let p): "printer:" + p.id.uuidString
        case .machine(let m): "machine:" + m.id
        case .nearby(let n): "nearby:" + n.id
        }
    }

    var name: String {
        switch self {
        case .onScreen: "ON SCREEN"
        case .printer(let p): p.name.uppercased()
        case .machine(let m): m.name.uppercased()
        case .nearby(let n): n.name.uppercased()
        }
    }

    /// Printed on this phone, with nothing sent to the server.
    var isLocal: Bool {
        if case .machine = self { return false }
        return true
    }

    /// What the TO row reads.
    var toLabel: String { "MYSELF: \(name)" }
}

/// The device list's three groups, in order.
struct MyselfGroups: Equatable, Sendable {
    var phone: [MyselfDevice]
    var machines: [MyselfDevice]
    var nearby: [MyselfDevice]
}

enum Myself {
    /// THIS PHONE is ON SCREEN then each printer in the order added; OTHER
    /// MACHINES as the server orders them; NEARBY leaves out any printer
    /// already saved, by Bluetooth identifier or network address.
    static func groups(printers: [LocalPrinter], machines: [OwnMachine], nearby: [NearbyPrinter]) -> MyselfGroups {
        let ids = Set(printers.map(\.id))
        let addresses = Set(printers.compactMap(\.address))
        let fresh = nearby.filter { n in
            switch n.source {
            case .bluetooth(let u): !ids.contains(u)
            case .network(let a): !addresses.contains(a)
            }
        }
        return MyselfGroups(
            phone: [.onScreen] + printers.map(MyselfDevice.printer),
            machines: machines.map(MyselfDevice.machine),
            nearby: fresh.map(MyselfDevice.nearby))
    }

    /// The transmission the renderer draws for a fax printed on this phone:
    /// a self send, so the content alone, as the server would mark it.
    static func transmission(id: String, html: String, from: Party, date: Date, photos: Int) -> [String: Any] {
        var party: [String: Any] = [:]
        if let n = from.name { party["name"] = n }
        if let n = from.number { party["number"] = n }
        if let h = from.handle { party["handle"] = h }
        return [
            "id": id,
            "from": party,
            "to": party,
            "date": ISO8601DateFormatter().string(from: date),
            "html": html,
            "photos": photos,
            "self": true,
        ]
    }
}

/// A fax the share extension drew and saved on the roll for a printer of
/// this phone. The extension has no Bluetooth central and no printer links,
/// and the app has no listener the extension can wake, so the job waits in
/// `pending-prints.json` in the app group and the app prints it the next
/// time it launches or comes to the foreground (`Machine.printPending`).
struct PendingPrint: Codable, Sendable, Equatable {
    var fax: String
    var printer: UUID
}

extension FaxStore {
    var localPrintersURL: URL { root.appendingPathComponent("local-printers.json") }
    var pendingPrintsURL: URL { root.appendingPathComponent("pending-prints.json") }

    func loadLocalPrinters() -> [LocalPrinter] {
        guard let data = try? Data(contentsOf: localPrintersURL) else { return [] }
        return (try? JSONDecoder().decode([LocalPrinter].self, from: data)) ?? []
    }

    func saveLocalPrinters(_ list: [LocalPrinter]) {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try JSONEncoder().encode(list).write(to: localPrintersURL, options: .atomic)
        } catch {
            Log.store.error("Could not save the printer list: \(error.localizedDescription, privacy: .public)")
        }
    }

    func pendingPrints() -> [PendingPrint] {
        guard let data = try? Data(contentsOf: pendingPrintsURL) else { return [] }
        return (try? JSONDecoder().decode([PendingPrint].self, from: data)) ?? []
    }

    func addPendingPrint(_ p: PendingPrint) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(pendingPrints() + [p]).write(to: pendingPrintsURL, options: .atomic)
    }

    /// Every pending print, and the file emptied.
    func takePendingPrints() -> [PendingPrint] {
        let list = pendingPrints()
        if !list.isEmpty { try? FileManager.default.removeItem(at: pendingPrintsURL) }
        return list
    }
}
