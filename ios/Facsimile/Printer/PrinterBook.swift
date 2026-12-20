import Foundation

/// The printers added on this phone, and what each still has to print.
/// docs/plans/2026-12-13-fast-multi-printer.md.
enum PrinterBook {
    /// UserDefaults key of the list (a JSON array of `PrinterChoice`).
    static let key = "printers"
    /// The one printer per phone before the list: read once, then removed.
    static let legacyKey = "printer"

    static func decode(_ data: Data?) -> [PrinterChoice] {
        guard let data, let list = try? JSONDecoder().decode([PrinterChoice].self, from: data) else { return [] }
        return list
    }

    static func encode(_ list: [PrinterChoice]) -> Data? { try? JSONEncoder().encode(list) }

    /// Adds `p` at the end; the same printer again replaces it in place,
    /// keeping its switches and its model (a saved profile is not rewritten,
    /// docs/plans/2026-12-18-epson-tm-m30iii.md).
    static func add(_ list: [PrinterChoice], _ p: PrinterChoice) -> [PrinterChoice] {
        guard let i = list.firstIndex(where: { $0.id == p.id }) else { return list + [p] }
        var out = list
        var q = p
        q.profile = list[i].profile
        q.enabled = list[i].enabled
        q.storeBands = list[i].storeBands
        q.storeBandsSet = list[i].storeBandsSet
        q.rotate = list[i].rotate
        q.cut = list[i].cut
        q.beep = list[i].beep
        out[i] = q
        return out
    }

    /// `p` as the model a network probe's `GS I` answer names
    /// (`NetPrinter.profile(maker:model:)`), when that is the TM-m30III
    /// (EPSON, TM-m30III) or the NT-861 (ZYWELL, P80) and `p` was saved as
    /// another: an older build saved a network TM-m30III as the NT-861. It
    /// takes the model's name; its switches stay, but STORE THEN PRINT takes
    /// the model's default unless set by hand. Nil when nothing changes.
    /// docs/plans/2026-12-18-epson-tm-m30iii.md.
    static func reidentify(_ p: PrinterChoice, maker: String?, model: String?) -> PrinterChoice? {
        guard p.isNetwork, maker != nil || model != nil else { return nil }
        let found = NetPrinter.profile(maker: maker, model: model)
        guard found == .tmm30iii || found == .nt861, found != p.profile else { return nil }
        var q = p
        q.profile = found
        q.name = NetPrinter.name(for: found)
        if !p.storeBandsSet { q.storeBands = found.storesBandsByDefault }
        return q
    }

    // The default machine: ON SCREEN (nil) or one printer. It gets every
    // fax; a printer that is the default is always on.
    // docs/plans/2026-12-13-fast-multi-printer.md, "Machines".

    /// UserDefaults key of the default machine: `on-screen` or a printer's ID.
    static let defaultKey = "defaultMachine"
    static let onScreen = "on-screen"

    static func encodeDefault(_ id: UUID?) -> String { id?.uuidString ?? onScreen }

    /// The default from what is stored: ON SCREEN (nil), or a printer in
    /// `list`. Nothing stored (a new install, or one from before machines)
    /// makes the first printer that is on the default, or ON SCREEN with
    /// none. A printer no longer in the list falls back to ON SCREEN.
    static func defaultOf(_ stored: String?, _ list: [PrinterChoice]) -> UUID? {
        switch stored {
        case nil: list.first(where: \.enabled)?.id
        case onScreen: nil
        case let s?: UUID(uuidString: s).flatMap { id in list.contains { $0.id == id } ? id : nil }
        }
    }

    /// The printers a received fax goes to: the default, and every other
    /// printer that is on.
    static func receivers(_ list: [PrinterChoice], _ defaultMachine: UUID?) -> [PrinterChoice] {
        list.filter { $0.enabled || $0.id == defaultMachine }
    }

    /// The default printer and the dots a row it prints, as the FAX sheet's
    /// previews are drawn (`PreviewDots`); nil for ON SCREEN.
    static func defaultPrinter(_ list: [PrinterChoice], _ defaultMachine: UUID?) -> DefaultPrinter? {
        guard let id = defaultMachine, let p = list.first(where: { $0.id == id }) else { return nil }
        return DefaultPrinter(id: id, dots: p.printDots)
    }

    static func remove(_ list: [PrinterChoice], _ id: UUID) -> [PrinterChoice] { list.filter { $0.id != id } }

    /// The one saved printer becomes the list, on; the faxes marked unprinted wait for it.
    static func migrate(_ legacy: PrinterChoice?, unprinted: [String]) -> (list: [PrinterChoice], queues: PrintQueues) {
        guard var p = legacy else { return ([], PrintQueues()) }
        p.enabled = true
        var q = PrintQueues()
        for id in unprinted { q = q.add(id, to: p.id) }
        return ([p], q)
    }
}

/// Each printer's queue: the fax IDs it has yet to print, in the order queued.
struct PrintQueues: Codable, Equatable, Sendable {
    var waiting: [UUID: [String]] = [:]

    func of(_ printer: UUID) -> [String] { waiting[printer] ?? [] }

    func add(_ fax: String, to printer: UUID) -> PrintQueues {
        var q = self
        var list = q.waiting[printer] ?? []
        if !list.contains(fax) { list.append(fax) }
        q.waiting[printer] = list
        return q
    }

    /// Queued for every printer that is on.
    func add(_ fax: String, to printers: [PrinterChoice]) -> PrintQueues {
        printers.filter(\.enabled).reduce(self) { $0.add(fax, to: $1.id) }
    }

    func done(_ fax: String, on printer: UUID) -> PrintQueues {
        var q = self
        let list = (q.waiting[printer] ?? []).filter { $0 != fax }
        q.waiting[printer] = list.isEmpty ? nil : list
        return q
    }

    func drop(_ printer: UUID) -> PrintQueues {
        var q = self
        q.waiting[printer] = nil
        return q
    }

    /// Some printer that is on still has to print `fax`.
    func waits(_ fax: String, printers: [PrinterChoice]) -> Bool {
        printers.contains { $0.enabled && of($0.id).contains(fax) }
    }

    /// Every fax some printer that is on still has to print.
    func unprinted(printers: [PrinterChoice]) -> Set<String> {
        Set(printers.filter(\.enabled).flatMap { of($0.id) })
    }

    /// Faxes waiting, summed over the printers that are on.
    func count(printers: [PrinterChoice]) -> Int {
        printers.filter(\.enabled).reduce(0) { $0 + of($1.id).count }
    }
}

/// Each printer's queue in the app group container as `print-queues.json`;
/// it replaces `unprinted.json`.
extension FaxStore {
    var queuesURL: URL { root.appendingPathComponent("print-queues.json") }

    var hasQueues: Bool { FileManager.default.fileExists(atPath: queuesURL.path) }

    func loadQueues() -> PrintQueues {
        guard let data = try? Data(contentsOf: queuesURL),
              let q = try? JSONDecoder().decode(PrintQueues.self, from: data) else { return PrintQueues() }
        return q
    }

    func saveQueues(_ q: PrintQueues) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(q).write(to: queuesURL, options: .atomic)
    }
}

extension PrinterChoice {
    /// The printer as MYSELF lists it.
    var local: LocalPrinter {
        LocalPrinter(id: id, name: displayName, enabled: enabled, address: isNetwork ? address : nil)
    }
}
