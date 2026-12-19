import Foundation

/// How far one recipient's copy of a sent fax got (docs/plans/2026-12-13-sent-faxes.md, "Status").
enum DeliveryStatus: String, Codable, Sendable, CaseIterable {
    /// The send response said no machine has claimed the address. Final.
    case unclaimed
    /// Held for the recipient's machines, not yet handed out. A recipient the
    /// send response answered 202 (nobody has claimed the address yet) is
    /// WAITING until a machine claims it.
    case waiting
    /// Handed to a machine, not yet confirmed.
    case sending
    /// Printed at every machine. Final.
    case ok
    /// Expired after 99 hours at a machine. Final.
    case fail
    /// Gone from the server with no known outcome. Final.
    case ended

    var isFinal: Bool { self == .unclaimed || self == .ok || self == .fail || self == .ended }

    var label: String {
        switch self {
        case .unclaimed: "UNCLAIMED"
        case .waiting: "WAITING"
        case .sending: "SENDING"
        case .ok: "OK"
        case .fail: "FAIL"
        case .ended: "ENDED"
        }
    }
}

/// One recipient of a sent fax: the address as sent (number, email address
/// or `~HANDLE`) and the name picked for it.
struct SentRecipient: Codable, Sendable, Equatable {
    var to: String
    var name: String?
    var status: DeliveryStatus

    /// What the roll prints after TO.
    var display: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name.uppercased() }
        return to.hasPrefix("~") ? to.uppercased() : PhoneNumber.display(to).uppercased()
    }
}

/// A fax this phone sent. Its HTML and JPEGs lie beside this record, and the
/// rendered PNG once the app has drawn it.
struct SentFax: Codable, Sendable, Identifiable, Equatable {
    /// The fax ID the phone made and posted.
    var id: String
    var ref: String
    var sentAt: Date
    /// This machine, as the header prints it: the number masked.
    var from: Party
    var photos: Int
    var recipients: [SentRecipient]
    /// Size of the rendered PNG; nil until drawn.
    var width: Int?
    var height: Int?
    var checkedAt: Date?
    /// Sent only to this account's own addresses: drawn as it prints, with
    /// no header. Nil on faxes kept before self sends.
    var isSelf: Bool? = nil

    var isRendered: Bool { width != nil && height != nil }
    var isSettled: Bool { recipients.allSatisfy(\.status.isFinal) }
}

/// Turns the server's answers into statuses. Pure, for the tests.
enum SentStatus {
    /// The server holds a fax 99 hours (`HOLD_MS` in server/src/store.ts).
    static let hold: TimeInterval = 99 * 3600
    /// The expiry cron runs every 15 minutes; an hour of slack.
    static let slack: TimeInterval = 3600

    /// Statuses from the `recipients` of a `POST /api/v1/faxes` response, by
    /// `to`; an address the response does not name is WAITING.
    static func initial(addresses: [String], names: [String?], response: [APIClient.RecipientResult]) -> [SentRecipient] {
        addresses.enumerated().map { i, to in
            let name = i < names.count ? names[i] : nil
            let match = response.first { $0.to.caseInsensitiveCompare(to) == .orderedSame }
                ?? (response.count == addresses.count ? response[i] : nil)
            let unclaimed = match.map { $0.status == 404 || $0.error == "unclaimed" } ?? false
            return SentRecipient(to: to, name: name, status: unclaimed ? .unclaimed : .waiting)
        }
    }

    /// One status from a recipient's transmissions (`{ state, result }`).
    static func aggregate(_ transmissions: [(state: String, result: String?)]) -> DeliveryStatus? {
        guard !transmissions.isEmpty else { return nil }
        if transmissions.contains(where: { $0.result == "FAIL" }) { return .fail }
        if transmissions.allSatisfy({ $0.state == "done" && $0.result == "OK" }) { return .ok }
        if transmissions.contains(where: { $0.state == "sent" }) { return .sending }
        return .waiting
    }

    /// The fax with statuses from a report body. Recipients the report does
    /// not name keep theirs.
    static func applying(report data: Data, to fax: SentFax, now: Date = Date()) -> SentFax {
        var next = fax
        next.checkedAt = now
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["transmissions"] as? [[String: Any]] else { return next }
        var byTo: [String: [(state: String, result: String?)]] = [:]
        for t in list {
            guard let to = t["to"] as? String else { continue }
            byTo[to.uppercased(), default: []].append((t["state"] as? String ?? "queued", t["result"] as? String))
        }
        for i in next.recipients.indices where next.recipients[i].status != .unclaimed {
            if let status = aggregate(byTo[next.recipients[i].to.uppercased()] ?? []) {
                next.recipients[i].status = status
            }
        }
        return next
    }

    /// The fax after the report said `404`: every record deleted. Within the
    /// hold that means every transmission printed; after it, the outcome is lost.
    static func applyingGone(to fax: SentFax, now: Date = Date()) -> SentFax {
        var next = fax
        next.checkedAt = now
        let expired = now.timeIntervalSince(fax.sentAt) >= hold
        for i in next.recipients.indices where !next.recipients[i].status.isFinal {
            next.recipients[i].status = expired ? .ended : .ok
        }
        return next
    }

    /// True when the server may still hold the fax.
    static func worthAsking(_ fax: SentFax, now: Date = Date()) -> Bool {
        !fax.isSettled && now.timeIntervalSince(fax.sentAt) < hold + slack
    }

    /// A fax past the hold that was never settled: its open recipients ENDED.
    static func expired(_ fax: SentFax, now: Date = Date()) -> SentFax? {
        guard !fax.isSettled, !worthAsking(fax, now: now) else { return nil }
        var next = fax
        for i in next.recipients.indices where !next.recipients[i].status.isFinal { next.recipients[i].status = .ended }
        return next
    }

    /// An address masked as `mask()` in server/src/index.ts masks it.
    static func mask(_ address: String) -> String {
        if address.contains("@") {
            guard let at = address.lastIndex(of: "@"), at > address.startIndex else { return address }
            return String(address.prefix(1)) + "***" + String(address[at...])
        }
        guard address.hasPrefix("+"), address.count > 8 else { return address }
        return String(address.prefix(4)) + String(repeating: "*", count: address.count - 8) + String(address.suffix(4))
    }

    /// The transmission the renderer draws for a sent fax, as the server would build it.
    static func transmission(for fax: SentFax, html: String) -> [String: Any] {
        func party(_ p: Party) -> [String: Any] {
            var o: [String: Any] = [:]
            if let n = p.name { o["name"] = n }
            if let n = p.number { o["number"] = n }
            if let h = p.handle { o["handle"] = h }
            return o
        }
        var t: [String: Any] = [
            "id": fax.id,
            "ref": fax.ref,
            "from": party(fax.from),
            "date": ISO8601DateFormatter().string(from: fax.sentAt),
            "html": html,
            "photos": fax.photos,
        ]
        if let first = fax.recipients.first {
            t["to"] = party(Party(name: first.name?.uppercased(), number: first.to.hasPrefix("~") ? first.to.uppercased() : mask(first.to)))
        }
        if fax.isSelf == true { t["self"] = true }
        return t
    }
}

extension FaxStore {
    /// The newest sent faxes kept; older ones are deleted with their files.
    static let sentLimit = 100

    var sentDirectory: URL { root.appendingPathComponent("sent", isDirectory: true) }

    private func sentURL(_ id: String, _ suffix: String) -> URL {
        sentDirectory.appendingPathComponent(Self.fileSafe(id) + suffix)
    }

    func sentHTMLURL(_ fax: SentFax) -> URL { sentURL(fax.id, ".html") }
    func sentImageURL(_ fax: SentFax) -> URL { sentURL(fax.id, ".png") }
    func sentPhotoURL(_ fax: SentFax, index: Int) -> URL { sentURL(fax.id, "-\(index).jpg") }

    private static let sentEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    private static let sentDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Saves a sent fax with its HTML and JPEGs, then prunes past `sentLimit`.
    @discardableResult
    func saveSent(_ fax: SentFax, html: String, jpegs: [Data], limit: Int = FaxStore.sentLimit) throws -> SentFax {
        try FileManager.default.createDirectory(at: sentDirectory, withIntermediateDirectories: true)
        for (n, jpeg) in jpegs.enumerated() {
            try jpeg.write(to: sentPhotoURL(fax, index: n), options: .atomic)
        }
        try Data(html.utf8).write(to: sentHTMLURL(fax), options: .atomic)
        try updateSent(fax)
        pruneSent(limit: limit)
        return fax
    }

    /// Rewrites a sent fax's record (statuses, rendered size).
    func updateSent(_ fax: SentFax) throws {
        try FileManager.default.createDirectory(at: sentDirectory, withIntermediateDirectories: true)
        try Self.sentEncoder.encode(fax).write(to: sentURL(fax.id, ".json"), options: .atomic)
    }

    /// Every sent fax, oldest first (the roll's order).
    func listSent() -> [SentFax] {
        let files = (try? FileManager.default.contentsOfDirectory(at: sentDirectory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> SentFax? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? Self.sentDecoder.decode(SentFax.self, from: data)
            }
            .sorted { ($0.sentAt, $0.id) < ($1.sentAt, $1.id) }
    }

    func sentHTML(_ fax: SentFax) -> String? {
        (try? Data(contentsOf: sentHTMLURL(fax))).map { String(decoding: $0, as: UTF8.self) }
    }

    func removeSent(_ fax: SentFax) {
        let fm = FileManager.default
        var urls = [sentURL(fax.id, ".json"), sentHTMLURL(fax), sentImageURL(fax)]
        urls += (0..<max(fax.photos, 0)).map { sentPhotoURL(fax, index: $0) }
        for url in urls { try? fm.removeItem(at: url) }
    }

    /// Deletes all but the newest `limit` sent faxes.
    func pruneSent(limit: Int = FaxStore.sentLimit) {
        let all = listSent()
        guard all.count > limit else { return }
        for fax in all.prefix(all.count - limit) { removeSent(fax) }
        Log.store.info("Pruned \(all.count - limit) sent faxes")
    }

    func removeAllSent() throws {
        if FileManager.default.fileExists(atPath: sentDirectory.path) {
            try FileManager.default.removeItem(at: sentDirectory)
        }
    }
}
