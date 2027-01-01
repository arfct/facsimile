import Foundation

/// How far one recipient's copy of a sent fax got (docs/plans/2026-12-13-sent-faxes.md, "Status";
/// docs/plans/2026-12-29-fax-states.md for the words and their order).
enum DeliveryStatus: String, Codable, Sendable, CaseIterable {
    /// The send response said no machine has claimed the address. Final.
    case unclaimed
    /// Held for the recipient's machines, not yet handed out. A recipient the
    /// send response answered 202 (nobody has claimed the address yet) is
    /// WAITING until a machine claims it.
    case waiting
    /// Handed to a machine, not yet confirmed: the server still holds it, so
    /// it reads as WAITING does.
    case sending
    /// DELIVERED: a machine of the recipient's has it, whichever. Its raw value is older than the
    /// name, kept for the records saved before. Final for the report; the
    /// receipts may still move it to PRINTED or SEEN.
    case ok
    /// SEEN: the sheet was on screen in a recipient's app. The last step.
    case viewed
    /// A receipt printer printed it.
    case printed
    /// Expired after 99 hours at a machine. Final.
    case fail
    /// Gone from the server with no known outcome. Final.
    case ended

    /// No transmission is still to go: the report has nothing more to say.
    var isFinal: Bool { self != .waiting && self != .sending }

    /// Delivered and not yet seen: the receipts may say more.
    var awaitsReceipt: Bool { self == .ok || self == .printed }

    /// The order of the steps after the send; a receipt never moves a
    /// recipient back.
    var step: Int {
        switch self {
        case .ok: 1
        case .printed: 2
        case .viewed: 3
        default: 0
        }
    }

    var label: String {
        switch self {
        case .unclaimed: "ERROR: UNCLAIMED"
        case .waiting, .sending: "WAITING FOR RECEIVER"
        case .ok: "DELIVERED"
        case .viewed: "SEEN"
        case .printed: "PRINTED"
        case .fail: "ERROR: NOT DELIVERED"
        case .ended: "ERROR: OUTCOME UNKNOWN"
        }
    }
}

/// One recipient of a sent fax: the address as sent (number, email address
/// or `~HANDLE`) and the name picked for it.
struct SentRecipient: Codable, Sendable, Equatable {
    var to: String
    var name: String?
    var status: DeliveryStatus
    /// When it was first viewed and printed, from the receipts.
    var viewedAt: Date? = nil
    var printedAt: Date? = nil

    /// The time the line gives after its status: PRINTED and SEEN have one.
    var statusTime: Date? {
        switch status {
        case .viewed: viewedAt
        case .printed: printedAt
        default: nil
        }
    }

    /// The same person as the FAX sheet's TO takes them. Nil for a fax sent in
    /// a message, which had no address.
    var recipient: Recipient? {
        if to == FaxMessage.recipient { return nil }
        return to.hasPrefix("~") ? Recipient(person: String(to.dropFirst()), name: name) : Recipient(name: name, number: to)
    }

    /// What the roll prints after TO: the name, if any, then the address.
    var display: String {
        Recipient.display(name: name, address: to.hasPrefix("~") ? to : PhoneNumber.display(to))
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
    /// Each photo's MIME type, when one is not a JPEG: a forwarded photo
    /// keeps its own. The files are named `.jpg` whatever they are.
    var photoTypes: [String]? = nil

    func photoType(_ n: Int) -> String {
        guard let photoTypes, photoTypes.indices.contains(n) else { return "image/jpeg" }
        return photoTypes[n]
    }

    var isRendered: Bool { width != nil && height != nil }
    /// Nothing more to learn: every recipient is final and none is
    /// delivered but not yet seen.
    var isSettled: Bool { recipients.allSatisfy { $0.status.isFinal && !$0.status.awaitsReceipt } }
    /// Every transmission is done: only the receipts can say more.
    var isDelivered: Bool { recipients.allSatisfy(\.status.isFinal) }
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

    /// One status from a recipient's transmissions (`{ state, result }`):
    /// delivered once any machine of theirs has it, failed when all have.
    static func aggregate(_ transmissions: [(state: String, result: String?)]) -> DeliveryStatus? {
        guard !transmissions.isEmpty else { return nil }
        if transmissions.contains(where: { $0.result == "OK" }) { return .ok }
        if transmissions.allSatisfy({ $0.result == "FAIL" }) { return .fail }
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
                // The receipts took this recipient past DELIVERED: it stays.
                if next.recipients[i].status.step > 1 { continue }
                next.recipients[i].status = status
            }
        }
        return next
    }

    /// The fax with steps from a `GET /api/v1/faxes/{id}/receipts` body: each
    /// recipient goes to the furthest step any of its transmissions reached,
    /// with the first time that step was reached, never back. UNCLAIMED and
    /// FAIL stay.
    static func applying(receipts data: Data, to fax: SentFax, now: Date = Date()) -> SentFax {
        var next = fax
        next.checkedAt = now
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["receipts"] as? [[String: Any]] else { return next }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        func date(_ v: Any?) -> Date? { (v as? String).flatMap { iso.date(from: $0) ?? plain.date(from: $0) } }
        var byTo: [String: [(viewed: Date?, printed: Date?)]] = [:]
        for r in list {
            guard let to = r["to"] as? String, r["delivered"] is String else { continue }
            byTo[to.uppercased(), default: []].append((date(r["viewed"]), date(r["printed"])))
        }
        for i in next.recipients.indices {
            var r = next.recipients[i]
            guard r.status != .unclaimed, r.status != .fail, let got = byTo[r.to.uppercased()] else { continue }
            let printed = got.compactMap(\.printed).min()
            let viewed = got.compactMap(\.viewed).min()
            let status: DeliveryStatus = viewed != nil ? .viewed : printed != nil ? .printed : .ok
            if status.step >= r.status.step {
                r.status = status
                r.viewedAt = viewed ?? r.viewedAt
                r.printedAt = printed ?? r.printedAt
            }
            next.recipients[i] = r
        }
        return next
    }

    /// The fax after the report said `404`: every record deleted. Within the
    /// hold that means every transmission ended OK, DELIVERED (the receipts,
    /// asked first, say if it went further); after it, the outcome is lost.
    static func applyingGone(to fax: SentFax, now: Date = Date()) -> SentFax {
        var next = fax
        next.checkedAt = now
        let expired = now.timeIntervalSince(fax.sentAt) >= hold
        for i in next.recipients.indices where !next.recipients[i].status.isFinal {
            next.recipients[i].status = expired ? .ended : .ok
        }
        return next
    }

    /// True when the server may still hold the fax or its receipts.
    static func worthAsking(_ fax: SentFax, now: Date = Date()) -> Bool {
        !fax.isSettled && now.timeIntervalSince(fax.sentAt) < hold + slack
    }

    /// Whether to ask for the receipts after the report: some recipient is
    /// delivered, or the report is gone.
    static func wantsReceipts(_ fax: SentFax, reportGone: Bool) -> Bool {
        reportGone || fax.recipients.contains { $0.status.awaitsReceipt }
    }

    /// A fax past the hold with a transmission never done: its open
    /// recipients ENDED. DELIVERED, PRINTED and SEEN stay as they are.
    static func expired(_ fax: SentFax, now: Date = Date()) -> SentFax? {
        guard !fax.isDelivered, !worthAsking(fax, now: now) else { return nil }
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
    /// A drawing of it at a printer's width, kept (`PrintWidth`).
    func sentPrintRowsURL(_ fax: SentFax, dots: Int) -> URL { sentURL(fax.id, "-print-\(dots).rows") }

    /// What it was drawn from, for drawing it again at a printer's width;
    /// nil when its HTML is gone.
    func sentSource(_ fax: SentFax) -> FaxSource? {
        guard let html = sentHTML(fax) else { return nil }
        var photos: [FaxSource.Photo] = []
        for n in 0..<max(fax.photos, 0) {
            guard let data = try? Data(contentsOf: sentPhotoURL(fax, index: n)) else { return nil }
            photos.append(FaxSource.Photo(data: data, type: fax.photoType(n)))
        }
        return FaxSource(transmission: SentStatus.transmission(for: fax, html: html), photos: photos)
    }

    /// Whether `sentSource` has all it needs, without reading it: SEND AGAIN
    /// is offered.
    func hasSentSource(_ fax: SentFax) -> Bool {
        let urls = [sentHTMLURL(fax)] + (0..<max(fax.photos, 0)).map { sentPhotoURL(fax, index: $0) }
        return urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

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
        // Drawings kept at printers' widths.
        let prefix = Self.fileSafe(fax.id) + "-print-"
        let files = (try? fm.contentsOfDirectory(at: sentDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.lastPathComponent.hasPrefix(prefix) { try? fm.removeItem(at: url) }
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
