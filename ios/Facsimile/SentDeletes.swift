import Foundation

/// The sent faxes deleted on this phone that the server must delete too
/// (docs/plans/2026-12-21-print-and-delete.md, decisions 5 and 7). Pure, for
/// the tests; `sent-deletes.json` beside the roll keeps it, so a delete made
/// offline is made again, as receipt reports are, until the server answers
/// `200` or `404` or the hold is over.
struct SentDeletes: Codable, Equatable, Sendable {
    struct Pending: Codable, Equatable, Hashable, Sendable {
        var id: String
        var sentAt: Date
    }

    var pending: [Pending] = []

    /// Whether deleting `fax` asks the server: a recipient not final (the
    /// server may still send it), or within the hold (its receipts are
    /// still there). Past the hold the server has expired the fax.
    static func asksServer(_ fax: SentFax, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(fax.sentAt)
        if !fax.isDelivered { return age < SentStatus.hold + SentStatus.slack }
        return age < SentStatus.hold
    }

    /// `fax` deleted on the phone: kept to delete on the server when it asks.
    func deleting(_ fax: SentFax, now: Date = Date()) -> SentDeletes {
        guard Self.asksServer(fax, now: now), !pending.contains(where: { $0.id == fax.id }) else { return self }
        var out = self
        out.pending.append(Pending(id: fax.id, sentAt: fax.sentAt))
        return out
    }

    /// The server answered `200` or `404`: done.
    func answered(_ id: String) -> SentDeletes {
        var out = self
        out.pending.removeAll { $0.id == id }
        return out
    }

    /// Drops those sent more than the hold (and the expiry's slack) ago:
    /// the server has nothing left of them.
    func pruned(now: Date = Date()) -> SentDeletes {
        var out = self
        out.pending.removeAll { now.timeIntervalSince($0.sentAt) >= SentStatus.hold + SentStatus.slack }
        return out
    }
}

extension FaxStore {
    var sentDeletesURL: URL { root.appendingPathComponent("sent-deletes.json") }

    func loadSentDeletes() -> SentDeletes {
        guard let data = try? Data(contentsOf: sentDeletesURL) else { return SentDeletes() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(SentDeletes.self, from: data)) ?? SentDeletes()
    }

    func saveSentDeletes(_ deletes: SentDeletes) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? e.encode(deletes).write(to: sentDeletesURL, options: .atomic)
    }
}
