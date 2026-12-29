import Foundation

/// What this machine tells the senders of the faxes it received: VIEWED and
/// PRINTED (docs/plans/2026-12-20-viewed-printed.md, decisions 2, 3, 5 and 9).
/// Pure, for the tests; `receipts.json` beside the roll keeps it, so a report
/// that fails is sent again when the app next comes to the front.
struct ReceiptOutbox: Codable, Equatable, Sendable {
    enum Event: String, Codable, Sendable { case viewed, printed }

    /// A fax received from the server that may report: not MYSELF. When it
    /// came, and whether the server has its confirmation (before which it
    /// has no receipt to add to).
    struct Received: Codable, Equatable, Sendable {
        var at: Date
        var confirmed = false
    }

    struct Report: Codable, Hashable, Sendable {
        var transmission: String
        var event: Event
    }

    var received: [String: Received] = [:]
    /// Recorded here, not yet answered `204` or `404`.
    var pending: [Report] = []
    /// Reported, or given up: never again.
    var done: [String: [Event]] = [:]

    /// The server keeps a receipt 99 hours (`HOLD_MS`).
    static let hold: TimeInterval = SentStatus.hold

    func receivedFax(_ tid: String, now: Date = Date()) -> ReceiptOutbox {
        guard received[tid] == nil else { return self }
        var out = self
        out.received[tid] = Received(at: now)
        return out
    }

    func confirmed(_ tid: String) -> ReceiptOutbox {
        guard received[tid]?.confirmed == false else { return self }
        var out = self
        out.received[tid]?.confirmed = true
        return out
    }

    /// Records `event` for a received fax, once. Off (`enabled` false), a
    /// fax not received from the server, or one already reported: unchanged.
    func record(_ tid: String, _ event: Event, enabled: Bool) -> ReceiptOutbox {
        guard enabled, received[tid] != nil, !(done[tid] ?? []).contains(event),
              !pending.contains(Report(transmission: tid, event: event)) else { return self }
        var out = self
        out.pending.append(Report(transmission: tid, event: event))
        return out
    }

    /// The reports to send now: those whose fax the server has confirmed.
    var sendable: [Report] { pending.filter { received[$0.transmission]?.confirmed == true } }

    /// A report answered `204` or `404`: not sent again.
    func answered(_ report: Report) -> ReceiptOutbox {
        var out = self
        out.pending.removeAll { $0 == report }
        out.done[report.transmission, default: []].append(report.event)
        return out
    }

    /// The fax deleted from the roll: a report still waiting for it is
    /// dropped (docs/plans/2026-12-21-print-and-delete.md, decision 4).
    func deleted(_ tid: String) -> ReceiptOutbox {
        guard pending.contains(where: { $0.transmission == tid }) else { return self }
        var out = self
        out.pending.removeAll { $0.transmission == tid }
        return out
    }

    /// RECEIPTS turned off: what waits is not sent.
    func cleared() -> ReceiptOutbox {
        var out = self
        out.pending = []
        return out
    }

    /// Forgets faxes received more than the hold ago: the server has no
    /// receipt left for them.
    func pruned(now: Date = Date()) -> ReceiptOutbox {
        let old = Set(received.filter { now.timeIntervalSince($0.value.at) >= Self.hold }.keys)
        guard !old.isEmpty else { return self }
        var out = self
        for tid in old {
            out.received[tid] = nil
            out.done[tid] = nil
        }
        out.pending.removeAll { old.contains($0.transmission) }
        return out
    }

    /// The faxes whose print job just ended printed. One the printer was asked
    /// about and did not confirm reports nothing, nor does a failed one
    /// (docs/plans/2026-12-29-fax-states.md).
    static func newlyPrinted(from old: PrintJobs, to new: PrintJobs) -> [String] {
        func printed(_ j: PrintJob?) -> Bool { j?.state == .printed }
        return new.jobs.keys.filter { printed(new[$0]) && !printed(old[$0]) }.sorted()
    }
}

/// The RECEIPTS setting (decision 9): on unless turned off.
enum ReceiptsSetting {
    static let key = "receipts"

    static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

extension FaxStore {
    var receiptsURL: URL { root.appendingPathComponent("receipts.json") }

    func loadReceipts() -> ReceiptOutbox {
        guard let data = try? Data(contentsOf: receiptsURL) else { return ReceiptOutbox() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(ReceiptOutbox.self, from: data)) ?? ReceiptOutbox()
    }

    func saveReceipts(_ outbox: ReceiptOutbox) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? e.encode(outbox).write(to: receiptsURL, options: .atomic)
    }
}
